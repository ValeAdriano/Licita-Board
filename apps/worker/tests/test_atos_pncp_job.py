"""Job monitorar_atos_pncp com banco (VV_ADMIN_URL_TEST): CA-3, CA-4, CA-5, A x B e CA-7, com as fixtures gravadas do PNCP e HTTP falso."""

import copy
import json
import os
import re
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import psycopg
import pytest

from tests.test_checklist import _empresa
from tests.test_coleta import _admin, _n
from worker.atos_pncp import enfileirar, monitorar_edital
from worker.pesquisa.http import ErroTransitorio
from worker.rules.atos_pncp import classificar_arquivo

pytestmark = pytest.mark.skipif(
    not os.environ.get("VV_ADMIN_URL_TEST"), reason="sem banco de teste"
)
FX = Path(__file__).parent / "fixtures" / "pncp_atos"
AGORA = datetime(2026, 12, 8, 12, 0, tzinfo=UTC)
MUNICIPIO = "46523171000104-1-000111/2024"  # arquivos tipo 16 (heurística de título)
FEDERAL = "33663683000116-1-001446/2024"  # ata e contratos estruturados
CABIVEIS = 3  # impugnação respondida, homologação e adjudicação do município


class Http:
    """PNCP falso: serve as fixtures por compra; `falha` faz a rota levantar o erro dado."""

    def __init__(self) -> None:
        self.chamadas: list[str] = []
        self.falha: dict[str, Exception] = {}
        self.arquivos: dict[str, Any] = {}

    def get_json(self, url: str, params: dict[str, Any] | None = None) -> Any:
        self.chamadas.append(url)
        m = re.search(r"/orgaos/(\d{14})/(?:compras|contratos/contratacao)/(\d{4})/(\d+)", url)
        assert m, url
        chave = f"{m[1]}_{m[2]}_{m[3]}"
        for sufixo, erro in self.falha.items():
            if (url.endswith(sufixo) and chave in sufixo) or sufixo == chave:
                raise erro
        arq = url.rsplit("/", 1)[-1]
        if arq == "arquivos" and chave in self.arquivos:
            return self.arquivos[chave]
        nome = {"historico": "historico", "arquivos": "arquivos", "atas": "atas"}.get(
            arq, "contratos"
        )
        f = FX / f"{nome}_{chave}.json"
        if not f.exists():
            return {"data": [], "paginasRestantes": 0} if nome in ("atas", "contratos") else []
        r = json.loads(f.read_text())
        if params and params.get("pagina", 1) > 1 and isinstance(r, list):
            return []
        return r


def _edital(id_externo: str) -> str:
    fonte = _admin("select id from ops.fontes where slug = 'pncp'")[0][0]
    org = _admin(
        "insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values (%s, 'Órgão', 'PR', '4106902') returning id",
        f"{uuid.uuid4().int % 10**14:014d}",
    )[0][0]
    return str(
        _admin(
            "insert into pub.editais (fonte_id, id_externo, orgao_id, objeto, hash_conteudo) values (%s, %s, %s, 'x', repeat('a', 64)) returning id",
            fonte, id_externo, org,
        )[0][0]
    )  # fmt: skip


def _acomp(emp: str, ed: str, status: str = "acompanhando") -> str:
    return str(
        _admin(
            "insert into priv.acompanhamentos (empresa_id, edital_id, status) values (%s, %s, %s) returning id",
            emp, ed, status,
        )[0][0]
    )  # fmt: skip


@pytest.fixture
def cena() -> Any:
    assert _admin("select current_database()")[0][0] != "vv"
    a, b = _empresa("Atos A"), _empresa("Atos B")
    ed = _edital(MUNICIPIO)
    ed2 = _edital(FEDERAL)
    ac_a, ac_b = _acomp(a, ed), _acomp(b, ed)
    ac_a2 = _acomp(a, ed2)
    conn = psycopg.connect(os.environ["VV_ADMIN_URL_TEST"])
    conn.execute("set role vv_worker")
    conn.commit()
    yield conn, {"a": a, "b": b, "ed": ed, "ed2": ed2, "ac_a": ac_a, "ac_b": ac_b, "ac_a2": ac_a2}
    conn.close()
    _admin("delete from ops.jobs where tipo = 'monitorar_atos_pncp'")
    _admin("delete from priv.agenda_propostas")
    _admin("delete from priv.documentos_posteriores")
    _admin("delete from ops.atos_pncp_checagens")
    _admin("delete from priv.acompanhamentos")
    _admin("alter table core.empresas disable trigger user")
    _admin("delete from core.empresas where id in (%s, %s)", a, b)
    _admin("alter table core.empresas enable trigger user")
    _admin("delete from pub.editais where id in (%s, %s)", ed, ed2)


def _docs(ac: str) -> int:
    return _n(
        f"select count(*) from priv.documentos_posteriores where acompanhamento_id = '{ac}' and origem = 'pncp'"
    )


def _renovar(ed: str) -> None:  # simula "linha nova no historico" apagando o marco visto
    _admin(
        "update ops.atos_pncp_checagens set ultimo_log_em = '2000-01-01T00:00:00' where edital_id = %s",
        ed,
    )


def test_uma_linha_por_empresa_sem_evento_e_sem_duplicar_ca3_ca5(cena: Any) -> None:
    conn, c = cena
    http = Http()
    r = monitorar_edital(conn, c["ed"], http, AGORA)
    assert r["novo"] == 2 * _docs(c["ac_a"]) > 0  # A e B: uma linha por empresa, mesma compra
    assert _docs(c["ac_a"]) == _docs(c["ac_b"])
    assert (
        _n(
            f"select count(*) from priv.documentos_posteriores where empresa_id = '{c['b']}' and acompanhamento_id = '{c['ac_a']}'"
        )
        == 0
    )
    assert _n("select count(*) from priv.agenda_propostas") == 2 * CABIVEIS
    assert (
        _n(
            f"select count(*) from priv.agenda_propostas where empresa_id = '{c['a']}' and status = 'pendente'"
        )
        == CABIVEIS
    )
    assert _n("select count(*) from priv.agenda_eventos") == 0  # CA-5
    # nenhum título nem dado do ato foi lido para fora: o link é o oficial
    assert (
        _n(
            "select count(*) from priv.documentos_posteriores where origem = 'pncp' and link_publico !~ '^https://pncp.gov.br/'"
        )
        == 0
    )
    # mesma rodada de novo: só o historico é consultado
    n = len(http.chamadas)
    assert monitorar_edital(conn, c["ed"], http, AGORA) == {"sem_novidade": 1}
    assert len(http.chamadas) == n + 1
    # com novidade aparente, nada duplica nem cria proposta nova
    _renovar(c["ed"])
    r2 = monitorar_edital(conn, c["ed"], http, AGORA)
    assert r2 == {"igual": r["novo"]}
    assert _n("select count(*) from priv.agenda_propostas") == 2 * CABIVEIS


def test_retificacao_atualiza_sem_proposta_nova_e_removido_nao_volta_ca3(cena: Any) -> None:
    conn, c = cena
    http = Http()
    monitorar_edital(conn, c["ed"], http, AGORA)
    arq = copy.deepcopy(json.loads((FX / "arquivos_46523171000104_2024_111.json").read_text()))
    hom = next(d for d in arq if d["tipoDocumentoId"] == 16 and "HOMOLOGACAO" in d["titulo"])
    hom["url"] = hom["url"] + "?v=2"
    http.arquivos["46523171000104_2024_111"] = arq
    antes = _n("select count(*) from priv.agenda_propostas")
    _renovar(c["ed"])
    r = monitorar_edital(conn, c["ed"], http, AGORA)
    assert r["atualizado"] == 4  # homologação e adjudicação, nas duas empresas
    assert _n("select count(*) from priv.agenda_propostas") == antes
    assert (
        _n("select count(*) from priv.documentos_posteriores where link_publico like '%?v=2'") == 4
    )
    # a pessoa remove um documento: não volta e não vira atualização
    pessoa = _admin(
        "insert into core.usuarios (email, nome, email_verificado_em) values (%s, 'Atos', now()) returning id",
        f"atos-{uuid.uuid4()}@exemplo.test",
    )[0][0]
    _admin(
        "update priv.documentos_posteriores set deleted_at = now(), removido_por = %s, removido_motivo = 'removido de teste' "
        "where acompanhamento_id = %s and origem = 'pncp' and tipo = 'homologacao'",
        pessoa, c["ac_a"],
    )  # fmt: skip
    _renovar(c["ed"])
    r = monitorar_edital(conn, c["ed"], http, AGORA)
    assert r.get("removido") == 1 and "novo" not in r
    assert (
        _n(
            f"select count(*) from priv.documentos_posteriores where acompanhamento_id = '{c['ac_a']}' and tipo = 'homologacao' and deleted_at is null"
        )
        == 0
    )


def test_ato_ja_registrado_a_mao_nao_duplica_ca4(cena: Any) -> None:
    conn, c = cena
    atos = [
        x
        for d in json.loads((FX / "arquivos_46523171000104_2024_111.json").read_text())
        for x in classificar_arquivo(d, MUNICIPIO)
    ]
    hom = next(x for x in atos if x.tipo == "homologacao")
    _admin(
        "insert into priv.documentos_posteriores (empresa_id, acompanhamento_id, tipo, data_ato, link_publico, numero) values (%s, %s, 'homologacao', %s, 'https://exemplo.test/h', 'digitado')",
        c["a"], c["ac_a"], hom.data_ato,
    )  # fmt: skip
    monitorar_edital(conn, c["ed"], Http(), AGORA)
    assert (
        _n(
            f"select count(*) from priv.documentos_posteriores where acompanhamento_id = '{c['ac_a']}' and tipo = 'homologacao'"
        )
        == 1
    )
    row = _admin(
        "select origem, numero, link_publico, id_externo, hash_conteudo from priv.documentos_posteriores where acompanhamento_id = %s and tipo = 'homologacao'",
        c["ac_a"],
    )[0]
    assert (
        row[0] == "manual" and row[1] == "digitado" and row[2] == "https://exemplo.test/h"
    )  # campo digitado intacto
    assert row[3] == hom.id_externo and row[4] == hom.hash_conteudo
    assert (
        _n(
            f"select count(*) from priv.documentos_posteriores where acompanhamento_id = '{c['ac_b']}' and tipo = 'homologacao'"
        )
        == 1
    )  # B não tem manual: cria
    assert (
        _n(
            f"select count(*) from priv.agenda_propostas where acompanhamento_id = '{c['ac_a']}' and documento_posterior_id in (select id from priv.documentos_posteriores where tipo = 'homologacao')"
        )
        == 0
    )


def test_federal_ata_e_contrato_so_do_mesmo_orgao_e_sem_pf(cena: Any) -> None:
    conn, c = cena
    r = monitorar_edital(conn, c["ed2"], Http(), AGORA)
    tipos = {
        t
        for (t,) in _admin(
            "select tipo from priv.documentos_posteriores where acompanhamento_id = %s", c["ac_a2"]
        )
    }
    assert "ata_registro_precos" in tipos and tipos <= {
        "ata_registro_precos",
        "contrato",
        "empenho",
    }
    assert r["novo"] == _docs(c["ac_a2"])


def test_falha_do_pncp_nao_para_outra_compra_e_fica_no_painel_ca7(cena: Any) -> None:
    conn, c = cena
    http = Http()
    for erro in (ErroTransitorio("http 504"), ErroTransitorio("http 429")):
        http.falha = {"46523171000104_2024_111": erro}
        with pytest.raises(ErroTransitorio):
            monitorar_edital(conn, c["ed"], http, AGORA)
    assert _admin(
        "select erro_tipo, falhas_consecutivas from ops.atos_pncp_checagens where edital_id = %s",
        c["ed"],
    ) == [("ErroTransitorio", 2)]
    assert _docs(c["ac_a"]) == 0
    # a outra compra segue normalmente (job próprio)
    assert monitorar_edital(conn, c["ed2"], http, AGORA)["novo"] > 0
    # PNCP volta: a compra que falhou é tratada na próxima tentativa e o contador zera; a mensagem do erro nunca é gravada
    http.falha = {}
    assert monitorar_edital(conn, c["ed"], http, AGORA)["novo"] > 0
    assert _admin(
        "select erro_tipo, falhas_consecutivas from ops.atos_pncp_checagens where edital_id = %s",
        c["ed"],
    ) == [(None, 0)]


def test_enfileirar_uma_vez_por_compra_e_so_monitoraveis(cena: Any) -> None:
    conn, c = cena
    enc_recente, enc_antigo = (
        _edital("10882594000165-1-000537/2024"),
        _edital("11111111000191-1-000001/2024"),
    )
    _acomp(c["a"], enc_recente, "encerrado")
    ac_antigo = _acomp(c["a"], enc_antigo, "encerrado")
    _admin("alter table priv.acompanhamentos disable trigger acompanhamentos_updated_at")
    _admin(
        "update priv.acompanhamentos set updated_at = %s where id = %s",
        AGORA - timedelta(days=200),
        ac_antigo,
    )
    _admin("alter table priv.acompanhamentos enable trigger acompanhamentos_updated_at")
    desistiu = _edital("22222222000191-1-000002/2024")
    _acomp(c["a"], desistiu, "desistiu")
    try:
        assert (
            enfileirar(conn, AGORA, AGORA.date()) == 3
        )  # município (A e B = 1), federal, encerrado recente
        assert enfileirar(conn, AGORA, AGORA.date()) == 3
        assert (
            _n("select count(*) from ops.jobs where tipo = 'monitorar_atos_pncp'") == 3
        )  # chave do dia: não duplica
    finally:
        _admin("delete from ops.jobs where tipo = 'monitorar_atos_pncp'")
        _admin(
            "delete from priv.acompanhamentos where edital_id in (%s, %s, %s)",
            enc_recente,
            enc_antigo,
            desistiu,
        )
        _admin(
            "delete from pub.editais where id in (%s, %s, %s)", enc_recente, enc_antigo, desistiu
        )
