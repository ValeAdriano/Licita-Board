"""Jobs da importação da planilha da agenda: leitura do .xlsx e prévia com banco (VV_ADMIN_URL_TEST). Dados fictícios."""

import io
import json
import os
import time
import uuid
import zipfile
from datetime import UTC, date, datetime
from typing import Any

import psycopg
import pytest
from openpyxl import Workbook

from tests.test_checklist import _cnpj, _empresa
from tests.test_coleta import _admin
from worker import planilha_agenda as pa

com_banco = pytest.mark.skipif(not os.environ.get("VV_ADMIN_URL_TEST"), reason="sem banco de teste")
CAB = [
    "Órgão",
    "Nº Edital",
    "Data de Abertura",
    "Item",
    "Marca",
    "Modelo",
    "Valor Unitário",
    "Obs",
    "Cor",
]


def _xlsx(*linhas: list[Any], abas: dict[str, list[list[Any]]] | None = None) -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = "Agenda"
    for x in linhas:
        ws.append(x)
    for nome, conteudo in (abas or {}).items():
        outra = wb.create_sheet(nome)
        for x in conteudo:
            outra.append(x)
    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


# --- leitura (sem banco) ----------------------------------------------------------------------------------


def test_le_valores_pulando_titulo_e_linhas_em_branco() -> None:
    p = pa.ler_planilha(
        _xlsx(
            ["AGENDA DE LICITAÇÕES 2026"],
            [],
            CAB,
            [
                "Município X",
                "12/2026",
                datetime(2026, 12, 20, 10, 0),
                1,
                "M",
                "Z",
                1234.5,
                None,
                "azul",
            ],
            [None] * 9,
            ["Município Y", 13, date(2026, 12, 21), 2.0, True, "", 1000, None, None],
        )
    )
    assert (p.aba, p.colunas) == ("Agenda", CAB)
    assert p.linhas[0] == (4, ["Município X", "12/2026", "2026-12-20T10:00", "1", "M", "Z", "1234,5", "", "azul"])  # fmt: skip
    assert p.linhas[1] == (6, ["Município Y", "13", "2026-12-21", "2", "Sim", "", "1000", "", ""])


def test_avisa_as_abas_que_nao_foram_lidas() -> None:
    p = pa.ler_planilha(
        _xlsx(CAB, ["X", "1/2026"], abas={"2025": [CAB, ["Y", "2/2025"]], "Vazia": []})
    )
    assert (p.aba, p.abas_ignoradas) == ("Agenda", ["2025"])


def test_aba_ignorada_grande_nao_recusa_o_arquivo(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(pa, "MAX_LINHAS", 2)
    antiga = [CAB, *[["Y", f"{n}/2025"] for n in range(1, 60)]]
    p = pa.ler_planilha(_xlsx(CAB, ["X", "1/2026"], abas={"2025": antiga}))
    assert (len(p.linhas), p.abas_ignoradas) == (1, ["2025"])


def test_recusa_planilha_hostil_com_motivo(monkeypatch: pytest.MonkeyPatch) -> None:
    with pytest.raises(pa.PlanilhaRecusada, match="abrir"):
        pa.ler_planilha(b"nao e zip")
    buf = io.BytesIO(_xlsx(CAB, ["X", "1/2026"]))
    with zipfile.ZipFile(buf, "a") as z:
        z.writestr("xl/vbaProject.bin", b"macro")
    with pytest.raises(pa.PlanilhaRecusada, match="macro"):
        pa.ler_planilha(buf.getvalue())
    with pytest.raises(pa.PlanilhaRecusada, match="cabeçalho"):
        pa.ler_planilha(_xlsx(["só um título"]))
    with pytest.raises(pa.PlanilhaRecusada, match="colunas"):
        pa.ler_planilha(_xlsx([f"c{i}" for i in range(61)], ["x"] * 61))
    with pytest.raises(pa.PlanilhaRecusada, match="linha 2"):
        pa.ler_planilha(_xlsx(CAB, ["x" * 5001]))
    with pytest.raises(pa.PlanilhaRecusada, match="colunas"):  # a 61ª vazia não esconde a 100ª
        pa.ler_planilha(_xlsx([*CAB, *[None] * 91, "longe"], ["x"]))
    with pytest.raises(pa.PlanilhaRecusada, match="fórmulas"):
        pa.ler_planilha(_xlsx(CAB, ["X", "1/2026", "=HOJE()"]))
    monkeypatch.setattr(pa, "MAX_LINHAS", 3)
    assert len(pa.ler_planilha(_xlsx(CAB, *[["X", "1/2026"]] * 3)).linhas) == 3
    with pytest.raises(pa.PlanilhaRecusada, match="mais de 3 linhas"):
        pa.ler_planilha(_xlsx(CAB, *[["X", "1/2026"]] * 4))
    monkeypatch.setattr(pa, "MAX_DESCOMPACTADO", 10)
    with pytest.raises(pa.PlanilhaRecusada, match="grande"):
        pa.ler_planilha(_xlsx(CAB, ["X", "1/2026"]))


ABA = "xl/worksheets/sheet1.xml"
NS = 'xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'


def _trocar(parte: str, conteudo: str) -> bytes:
    """A planilha válida com uma parte interna trocada."""
    saida = io.BytesIO()
    with (
        zipfile.ZipFile(io.BytesIO(_xlsx(CAB, ["X", "1/2026"]))) as de,
        zipfile.ZipFile(saida, "w", zipfile.ZIP_DEFLATED) as para,
    ):
        for p in de.infolist():
            para.writestr(p.filename, conteudo if p.filename == parte else de.read(p))
    return saida.getvalue()


def _aba(linhas: str) -> bytes:
    return _trocar(ABA, f"<worksheet {NS}><sheetData>{linhas}</sheetData></worksheet>")


@pytest.mark.parametrize(
    ("dados", "motivo"),
    [
        (lambda: _aba('<row r="2000000000"><c r="A1"><v>1</v></c></row>'), "depois da linha"),
        (lambda: _aba('<row r="-1"><c><v>1</v></c></row>'), "depois da linha"),
        (lambda: _aba("<row>" + "<c/>" * 2_100_000 + "</row>"), "formatação demais"),
        (lambda: _trocar("xl/styles.xml", f"<styleSheet {NS}>" + "<a/>" * 2_100_000 + "</styleSheet>"), "formatação demais"),
        (lambda: _trocar(ABA, f'<!DOCTYPE x [<!ENTITY a "b">]><worksheet {NS}/>'), "não foi possível ler"),
        (lambda: _aba('<row r="1"><c t="inlineStr"><is><t>' + "x" * 6_000 + " </t></is></c></row>"), "linha 1"),
    ],
)  # fmt: skip
def test_arquivo_montado_para_travar_o_worker_e_recusado_logo(dados: Any, motivo: str) -> None:
    arquivo = dados()
    inicio = time.monotonic()
    with pytest.raises(pa.PlanilhaRecusada, match=motivo):
        pa.ler_planilha(arquivo)
    assert time.monotonic() - inicio < 10


# --- com banco --------------------------------------------------------------------------------------------


class FakeS3:
    def __init__(self, dados: bytes) -> None:
        self.dados = dados

    def ler(self, chave: str) -> bytes:
        return self.dados

    def copiar(self, origem: str, destino: str) -> None:
        raise AssertionError("a importação só lê")

    def gravar(self, chave: str, dados: bytes) -> None:
        raise AssertionError("a importação só lê")

    def apagar(self, chave: str) -> None:
        raise AssertionError("a importação só lê")


@pytest.fixture
def cena() -> Any:
    assert _admin("select current_database()")[0][0] != "vv"
    emp, outra = _empresa("Planilha A"), _empresa("Planilha B")
    orgao = f"Município Planilha {uuid.uuid4().hex[:8]}"
    org = _admin(
        "insert into pub.orgaos (cnpj, razao_social, uf) values (%s, %s, 'PR') returning id", _cnpj(), orgao
    )[0][0]  # fmt: skip
    ed = _admin(
        "insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo, data_encerramento_propostas) "
        "select id, %s, %s, '12/2026', 'x', repeat('a', 64), %s from ops.fontes where slug = 'pncp' returning id",
        f"PL-{uuid.uuid4()}",
        org,
        datetime(2026, 12, 20, 13, 0, tzinfo=UTC),
    )[0][0]
    _admin(
        "insert into pub.edital_itens (edital_id, numero_item, descricao) select %s, n, 'Item' from generate_series(1, 2) n",
        ed,
    )
    conn = psycopg.connect(os.environ["VV_ADMIN_URL_TEST"])
    conn.execute("set role vv_worker")
    conn.commit()
    yield conn, emp, outra, orgao, str(ed)
    conn.close()
    for t in ("importacoes_agenda", "participacoes", "acompanhamentos", "documento_versoes", "documentos"):  # fmt: skip
        _admin(f"delete from priv.{t} where empresa_id in (%s, %s)", emp, outra)
    _admin("alter table core.empresas disable trigger user")
    _admin("alter table core.empresa_enquadramentos disable trigger user")
    _admin("delete from core.empresa_enquadramentos where empresa_id in (%s, %s)", emp, outra)
    _admin("alter table core.empresa_enquadramentos enable trigger user")
    _admin("delete from core.empresas where id in (%s, %s)", emp, outra)
    _admin("alter table core.empresas enable trigger user")


def _importacao(emp: str, status: str = "liberado", tipo: str = "agenda_planilha", real: str = pa.XLSX) -> str:  # fmt: skip
    doc = _admin(
        "insert into priv.documentos (empresa_id, tipo_id, descricao, sem_vencimento) select %s, id, 'Agenda', true from pub.tipos_documento where slug = %s returning id",
        emp,
        tipo,
    )[0][0]
    ver = _admin(
        "insert into priv.documento_versoes (empresa_id, documento_id, versao, arquivo_chave, nome_original, status_arquivo, tipo_real) values (%s, %s, 1, %s, 'a.xlsx', %s, %s) returning id",
        emp,
        doc,
        f"k-{uuid.uuid4()}",
        status,
        real,
    )[0][0]
    return str(
        _admin(
            "insert into priv.importacoes_agenda (empresa_id, documento_id, versao_id) values (%s, %s, %s) returning id",
            emp,
            doc,
            ver,
        )[0][0]
    )


def _mapear(imp: str, mapa: dict[str, int]) -> None:
    _admin("update priv.importacoes_agenda set status = 'calculando', mapeamento = %s::jsonb where id = %s", json.dumps(mapa), imp)  # fmt: skip


@com_banco
def test_le_e_classifica_sem_tocar_na_agenda(cena: Any) -> None:
    conn, emp, _, orgao, ed = cena
    dados = _xlsx(
        CAB,
        [
            orgao.upper(),
            "012/2026",
            "20/12/2026 10:00",
            1,
            "Marca",
            "Modelo",
            1234.5,
            "nota",
            "azul",
        ],
        [orgao, "12/2026", None, 1],
        [orgao, "12/2026", None, 9],
        ["Órgão que não existe", "12/2026"],
    )
    imp = _importacao(emp)
    assert pa.ler(conn, imp, FakeS3(dados), emp) == "lida"
    assert pa.ler(conn, imp, FakeS3(dados), emp) == "ja_processada"  # job repetido não duplica
    status, colunas, mapa, resumo = _admin("select status, colunas, mapeamento, resumo from priv.importacoes_agenda where id = %s", imp)[0]  # fmt: skip
    assert (status, colunas, resumo) == ("lida", CAB, {"lidas": 4})
    assert mapa["numero_edital"] == 1 and "Cor" not in mapa
    _mapear(imp, mapa)
    assert pa.previa(conn, imp, emp) == "previa"
    linhas = _admin("select linha, resultado, motivos, edital_id::text, valores, dados from priv.importacao_agenda_linhas where importacao_id = %s order by linha", imp)  # fmt: skip
    assert [(x[0], x[1]) for x in linhas] == [
        (2, "nova"), (3, "duplicada"), (4, "inconsistente"), (5, "inconsistente"),
    ]  # fmt: skip
    assert linhas[0][3] == ed
    assert linhas[0][4] == {"marca": "Marca", "modelo": "Modelo", "observacoes": "nota", "valor_unitario": "1234.5", "abertura": "2026-12-20T10:00:00-03:00"}  # fmt: skip
    assert linhas[0][5][-1] == "azul"  # coluna não mapeada continua guardada
    assert "item 9" in linhas[2][2][0] and "não encontrado" in linhas[3][2][0]
    assert _admin("select resumo from priv.importacoes_agenda where id = %s", imp)[0][0] == {
        "lidas": 4, "novas": 1, "duplicadas": 1, "inconsistentes": 2,
    }  # fmt: skip
    assert _admin("select count(*) from priv.acompanhamentos where empresa_id = %s", emp)[0][0] == 0


@com_banco
def test_ja_na_agenda_vale_so_para_a_propria_empresa(cena: Any) -> None:
    conn, emp, outra, orgao, ed = cena
    _admin("insert into priv.acompanhamentos (empresa_id, edital_id) values (%s, %s)", outra, ed)
    for dona, esperado in ((emp, "nova"), (outra, "duplicada")):
        imp = _importacao(dona)
        pa.ler(conn, imp, FakeS3(_xlsx(CAB, [orgao, "12/2026"])), dona)
        _mapear(imp, {"orgao": 0, "numero_edital": 1})
        assert pa.previa(conn, imp, dona) == "previa"
        assert _admin("select resultado from priv.importacao_agenda_linhas where importacao_id = %s", imp)[0][0] == esperado  # fmt: skip


@com_banco
def test_job_de_outra_empresa_arquivo_preso_e_tipo_errado(cena: Any) -> None:
    conn, emp, outra, _, _ = cena
    dados = FakeS3(_xlsx(CAB, ["X", "1/2026"]))
    imp = _importacao(emp)
    assert pa.ler(conn, imp, dados, outra) == "ja_processada"
    assert _admin("select status from priv.importacoes_agenda where id = %s", imp)[0][0] == "enviada"  # fmt: skip
    for ruim, motivo in (
        (_importacao(emp, status="quarentena"), "não liberado"),
        (_importacao(emp, tipo="edital_manual"), "não liberado"),
        (_importacao(emp, real="application/pdf"), ".xlsx"),
    ):
        assert pa.ler(conn, ruim, dados, emp) == "falhou"
        assert motivo in _admin("select erro from priv.importacoes_agenda where id = %s", ruim)[0][0]  # fmt: skip
    corrompida = _importacao(emp)
    assert pa.ler(conn, corrompida, FakeS3(b"lixo"), emp) == "falhou"
    assert _admin("select count(*) from priv.importacao_agenda_linhas where importacao_id = %s", corrompida)[0][0] == 0  # fmt: skip


@com_banco
def test_abertura_da_planilha_vale_para_todas_as_linhas_do_edital(cena: Any) -> None:
    conn, emp, _, orgao, ed = cena
    _admin("update pub.editais set data_encerramento_propostas = null where id = %s", ed)
    mapa = {"orgao": 0, "numero_edital": 1, "abertura": 2, "item": 3}
    for segunda, resultado in (("22/12/2026 09:00", "nova"), ("23/12/2026 09:00", "inconsistente")):
        imp = _importacao(emp)
        dados = _xlsx(CAB, [orgao, "12/2026", "22/12/2026", 1], [orgao, "12/2026", segunda, 2])
        assert pa.ler(conn, imp, FakeS3(dados), emp) == "lida"
        _mapear(imp, mapa)
        assert pa.previa(conn, imp, emp) == "previa"
        linhas = _admin("select resultado, valores ->> 'abertura' from priv.importacao_agenda_linhas where importacao_id = %s order by linha", imp)  # fmt: skip
        assert [x[0] for x in linhas] == [resultado] * 2
        if resultado == "nova":
            assert {x[1] for x in linhas} == {"2026-12-22T09:00:00-03:00"}
