"""Importação manual pelo link do PNCP (Fase 04): mesmo resultado da coleta, sem duplicar."""

import hashlib
import json
import os
import uuid
from typing import Any

import pytest

from tests.test_coleta import AGORA, _admin, _execucao, _n, conn  # noqa: F401
from tests.test_limpeza_pdf import pdf_sujo
from tests.test_pncp import FakeHttp
from worker.pesquisa.coleta import coletar
from worker.pesquisa.importacao import importar

pytestmark = pytest.mark.skipif(
    not os.environ.get("VV_ADMIN_URL_TEST"), reason="sem banco de teste"
)
LINK = "https://pncp.gov.br/app/editais/78200482000110/2026/298"


@pytest.fixture
def empresa() -> Any:
    eid = str(uuid.uuid4())
    _admin(
        "insert into core.empresas (id, razao_social, cnpj) values (%s, 'Teste Importação', '11222333000181')",
        eid,
    )
    yield eid
    _admin("delete from priv.importacoes")
    _admin("alter table core.empresas disable trigger user")
    _admin("delete from core.empresas where id = %s", eid)
    _admin("alter table core.empresas enable trigger user")


def _pedir(empresa: str, url: str) -> str:
    r = _admin(
        "insert into priv.importacoes (empresa_id, tipo, url) values (%s, 'url', %s) returning id",
        empresa,
        url,
    )
    return str(r[0][0])


def test_importa_edital_novo_como_manual_e_nao_duplica_com_a_coleta(
    conn: Any, empresa: str
) -> None:
    assert importar(conn, _pedir(empresa, LINK), FakeHttp()) == "novo"
    assert _admin("select origem, versao_atual from pub.editais")[0] == ("manual", 1)
    assert _n("select count(*) from pub.edital_itens") == 1
    assert _n("select count(*) from ops.jobs where tipo = 'baixar_arquivo_edital'") >= 1
    assert _admin("select status from priv.importacoes")[0][0] == "ok"
    # De novo, e depois a coleta automática do mesmo edital: mesma chave oficial, nada duplica.
    assert importar(conn, _pedir(empresa, LINK), FakeHttp()) == "igual"
    coletar(conn, _execucao(), FakeHttp(), AGORA)
    assert _n("select count(*) from pub.editais") == 2  # o importado + o outro da fixture
    assert (
        _n(
            "select count(*) from pub.edital_versoes where edital_id = (select id from pub.editais where origem = 'manual')"
        )
        == 1
    )


def test_endereco_desconhecido_ou_edital_inexistente_falha_com_motivo(
    conn: Any, empresa: str
) -> None:
    i = _pedir(empresa, "https://pncp.gov.br/outra-coisa")
    assert importar(conn, i, FakeHttp()) == "falhou"
    assert "não reconhecido" in _admin("select erro from priv.importacoes where id = %s", i)[0][0]
    j = _pedir(empresa, "https://pncp.gov.br/app/editais/11222333000181/2026/1")
    assert importar(conn, j, FakeHttp()) == "falhou"
    assert "não encontrado" in _admin("select erro from priv.importacoes where id = %s", j)[0][0]
    assert _n("select count(*) from pub.editais") == 0


# --- upload manual (spec 04 §13, Q-13b) ---------------------------------------------------------------
SHA = "b" * 64


PDF = pdf_sujo()


class FakeS3:
    def __init__(self, dados: bytes = PDF) -> None:
        self.dados = dados
        self.gravados: dict[str, bytes] = {}

    def ler(self, chave: str) -> bytes:
        return self.dados

    def copiar(self, origem: str, destino: str) -> None:
        raise AssertionError("o upload não copia o original")

    def gravar(self, chave: str, dados: bytes) -> None:
        self.gravados[chave] = dados

    def apagar(self, chave: str) -> None:
        raise AssertionError("nada é apagado")


def _documento(empresa: str, status: str = "liberado", sha: str = SHA) -> tuple[str, str]:
    doc = _admin(
        "insert into priv.documentos (empresa_id, tipo_id, descricao, sem_vencimento) "
        "select %s, id, 'Edital enviado', true from pub.tipos_documento where slug = 'edital_manual' returning id",
        empresa,
    )[0][0]
    ver = _admin(
        "insert into priv.documento_versoes (empresa_id, documento_id, versao, arquivo_chave, nome_original, status_arquivo, sha256, tamanho, tipo_real) "
        "values (%s, %s, 1, %s, 'edital.pdf', %s, %s, 1234, 'application/pdf') returning id",
        empresa,
        doc,
        f"quarentena/{uuid.uuid4()}",
        status,
        sha,
    )[0][0]
    return str(doc), str(ver)


def _pedir_upload(empresa: str, doc: str, versao: str, orgao: str = "Prefeitura de Exemplo") -> str:
    dados = json.dumps(
        {"versao_id": versao, "cnpj": "12345678000195", "orgao": orgao, "uf": "PR", "municipio": "Curitiba",
         "numero": "12/2026", "objeto": "Aquisição de veículos para a saúde", "abertura": "2026-12-20T10:00:00-03:00",
         "link": "https://prefeitura.exemplo.gov.br/edital/1"}
    )  # fmt: skip
    r = _admin(
        "insert into priv.importacoes (empresa_id, tipo, documento_id, dados) values (%s, 'upload', %s, %s::jsonb) returning id",
        empresa,
        doc,
        dados,
    )
    return str(r[0][0])


@pytest.fixture
def docs(empresa: str) -> Any:
    yield
    _admin("delete from priv.importacoes")
    _admin("delete from priv.documento_versoes where empresa_id = %s", empresa)
    _admin("delete from priv.documentos where empresa_id = %s", empresa)


def test_upload_vira_edital_manual_publico_e_nao_duplica(
    conn: Any, empresa: str, docs: None
) -> None:
    s3 = FakeS3()
    doc, ver = _documento(empresa)
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), s3) == "novo"
    ed = _admin(
        "select e.id, f.slug, e.id_externo, e.origem, e.numero_edital, e.link_origem, e.data_encerramento_propostas is not null and e.data_sessao is null, o.razao_social, o.uf "
        "from pub.editais e join ops.fontes f on f.id = e.fonte_id join pub.orgaos o on o.id = e.orgao_id"
    )
    [(eid, fonte, id_externo, origem, numero, link, tem_abertura, orgao, uf)] = ed
    assert (fonte, origem, numero, tem_abertura, orgao, uf) == (
        "manual", "manual", "12/2026", True, "Prefeitura de Exemplo", "PR"
    )  # fmt: skip
    assert id_externo.startswith("manual:") and len(id_externo) == 7 + 64
    assert link == "https://prefeitura.exemplo.gov.br/edital/1"
    [(chave, gravado)] = s3.gravados.items()
    sha = hashlib.sha256(gravado).hexdigest()
    assert chave == f"editais/{eid}/{sha}" and b"Fulano" not in gravado  # publicado sem metadados
    assert _admin(
        "select tipo, status_arquivo, arquivo_chave, url_origem, sha256, tamanho from pub.edital_arquivos where edital_id = %s",
        eid,
    ) == [("edital", "liberado", chave, None, sha, len(gravado))]
    assert _n("select count(*) from ops.jobs where tipo = 'extrair_texto'") == 1
    assert _n("select count(*) from ops.jobs where tipo = 'avaliar_relevancia'") == 1
    assert _n("select count(*) from pub.edital_versoes") == 1
    assert _admin("select status, edital_id from priv.importacoes")[0] == ("ok", eid)
    # o mesmo arquivo de novo: aponta o edital existente
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), s3) == "igual"
    assert _n("select count(*) from pub.editais") == 1
    assert _n("select count(*) from pub.edital_arquivos") == 1


def test_upload_nunca_altera_orgao_ja_conhecido(conn: Any, empresa: str, docs: None) -> None:
    _admin(
        "insert into pub.orgaos (cnpj, razao_social, uf, municipio) values ('12345678000195', 'Órgão Oficial', 'SC', 'Joinville')"
    )
    doc, ver = _documento(empresa)
    importar(conn, _pedir_upload(empresa, doc, ver, orgao="Nome Digitado"), FakeHttp(), FakeS3())
    assert _admin("select razao_social, uf from pub.orgaos") == [("Órgão Oficial", "SC")]


def test_upload_com_versao_nao_liberada_ou_alheia_falha(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa, status="bloqueado", sha="c" * 64)
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), FakeS3()) == "falhou"
    # versão de outro documento (payload forjado): o worker confere documento e empresa
    doc2, _ = _documento(empresa, sha="d" * 64)
    assert importar(conn, _pedir_upload(empresa, doc2, ver), FakeHttp(), FakeS3()) == "falhou"
    assert _n("select count(*) from pub.editais") == 0
    assert (
        _admin("select erro from priv.importacoes order by created_at limit 1")[0][0]
        == "arquivo não liberado"
    )


def test_upload_sem_armazenamento_falha_com_motivo(conn: Any, empresa: str, docs: None) -> None:
    doc, ver = _documento(empresa)
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), None) == "falhou"


def test_documento_excluido_ou_com_outro_tipo_nao_e_publicado(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa)
    iid = _pedir_upload(empresa, doc, ver)
    _admin("update priv.documentos set deleted_at = now() where id = %s", doc)
    assert importar(conn, iid, FakeHttp(), FakeS3()) == "falhou"
    assert _n("select count(*) from pub.editais") == 0


def test_mesmo_arquivo_com_abertura_diferente_vira_outro_edital(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa)
    importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), FakeS3())
    outro = _pedir_upload(empresa, doc, ver)
    _admin(
        "update priv.importacoes set dados = jsonb_set(dados, '{abertura}', to_jsonb('2026-12-22T10:00:00-03:00'::text)) where id = %s",
        outro,
    )
    assert (
        importar(conn, outro, FakeHttp(), FakeS3()) == "novo"
    )  # nunca herda a abertura de outro envio
    assert _n("select count(*) from pub.editais") == 2


class S3QueFalha(FakeS3):
    def gravar(self, chave: str, dados: bytes) -> None:
        raise OSError("S3 fora do ar")


def test_falha_na_copia_nao_deixa_edital_e_a_nova_tentativa_retoma(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa)
    iid = _pedir_upload(empresa, doc, ver)
    with pytest.raises(OSError):
        importar(conn, iid, FakeHttp(), S3QueFalha())
    assert _n("select count(*) from pub.editais") == 0
    assert _admin("select status from priv.importacoes where id = %s", iid)[0][0] == "processando"
    assert importar(conn, iid, FakeHttp(), FakeS3()) == "novo"  # o job voltou à fila e retoma
    assert _admin("select status from priv.importacoes where id = %s", iid)[0][0] == "ok"


class S3QueNaoLe(FakeS3):
    def ler(self, chave: str) -> bytes:
        raise OSError("S3 fora do ar")


def test_falha_ao_ler_o_arquivo_sobe_e_o_pedido_fica_para_retomar(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa)
    iid = _pedir_upload(empresa, doc, ver)
    with pytest.raises(OSError):
        importar(conn, iid, FakeHttp(), S3QueNaoLe())
    assert _admin("select status from priv.importacoes where id = %s", iid)[0][0] == "processando"
    assert _n("select count(*) from pub.editais") == 0


def test_upload_que_nao_e_pdf_ou_pdf_ilegivel_falha_sem_publicar(
    conn: Any, empresa: str, docs: None
) -> None:
    doc, ver = _documento(empresa)
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), FakeS3(b"lixo")) == "falhou"
    _admin("update priv.documento_versoes set tipo_real = 'image/png' where id = %s", ver)
    assert importar(conn, _pedir_upload(empresa, doc, ver), FakeHttp(), FakeS3()) == "falhou"
    assert _n("select count(*) from pub.editais") == 0
    assert {r[0] for r in _admin("select erro from priv.importacoes")} == {
        "não foi possível ler o PDF para retirar os metadados", "o edital enviado tem de ser PDF"
    }  # fmt: skip
