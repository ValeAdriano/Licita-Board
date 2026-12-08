import datetime as dt
import json
from pathlib import Path
from typing import Any

from worker.rules import atos_pncp as a

FX = Path(__file__).parent / "fixtures" / "pncp_atos"
COMPRA = "46523171000104-1-000111/2024"


def _j(nome: str) -> Any:
    return json.loads((FX / nome).read_text())


def _doc(tipo: int, titulo: str, **kw: Any) -> dict[str, Any]:
    d = {
        "sequencialDocumento": 9,
        "tipoDocumentoId": tipo,
        "titulo": titulo,
        "statusAtivo": True,
        "dataPublicacaoPncp": "2024-05-02T10:00:00",
        "url": "https://pncp.gov.br/x/9",
    }
    return d | kw


def test_fixture_municipio_ca1() -> None:
    atos = [
        x
        for d in _j("arquivos_46523171000104_2024_111.json")
        for x in a.classificar_arquivo(d, COMPRA)
    ]
    por = {(x.tipo, x.subtipo, x.id_externo.split(":")[-1]) for x in atos}
    assert ("decisao", "impugnacao", "5") in por
    assert ("outro", None, "3") in por and ("outro", None, "4") in por  # pedidos de terceiro
    assert ("outro", None, "6") in por  # termo de julgamento
    assert ("homologacao", None, "7") in por and ("adjudicacao", None, "adjudicacao") in por
    assert not any(x.id_externo.endswith(":2") for x in atos)  # edital fora
    pedido = next(x for x in atos if x.id_externo.endswith(":3"))
    assert pedido.observacao == "publicado no PNCP" and pedido.confianca == "provavel"
    h = [x for x in atos if x.id_externo.startswith(f"doc:{COMPRA}:7")]
    assert [x.id_externo for x in h] == [f"doc:{COMPRA}:7", f"doc:{COMPRA}:7:adjudicacao"]
    assert len({x.link_publico for x in h}) == 1 and h[0].data_ato == dt.date(2026, 5, 13)
    assert h[0].id_externo == f"doc:{COMPRA}:7"


def test_tipos_explicitos() -> None:
    esperado = {
        26: "homologacao",
        27: "ata_sessao",
        28: "ata_sessao",
        11: "ata_registro_precos",
        12: "contrato",
        17: "empenho",
    }
    for t, tipo in esperado.items():
        (x,) = a.classificar_arquivo(_doc(t, "qualquer"), COMPRA)
        assert (x.tipo, x.confianca) == (tipo, "certa")


def test_titulos() -> None:
    def c(t: str) -> list[tuple[str, str | None]]:
        return [(x.tipo, x.subtipo) for x in a.classificar_arquivo(_doc(16, t), COMPRA)]

    assert c("Decisão do Recurso") == [("decisao", "recurso")]
    assert c("Recurso Administrativo ACME") == [("outro", None)]
    assert c("Contrarrazões ACME") == [("outro", None)]
    assert c("Esclarecimento 01") == [("outro", None)]
    assert c("Resposta a esclarecimento 01") == [("decisao", "esclarecimento")]
    assert c("Homologação") == [("homologacao", None)]
    assert c("Adjudicação") == [("adjudicacao", None)]
    assert c("Foto da fachada") == [("outro", None)]
    assert a.classificar_arquivo(_doc(41, "Parecer"), COMPRA)[0].confianca == "provavel"
    assert a.classificar_arquivo(_doc(2, "Edital"), COMPRA) == []


def test_retirado_e_hash() -> None:
    (x,) = a.classificar_arquivo(_doc(26, "t", statusAtivo=False), COMPRA)
    assert "retirado no PNCP" in (x.observacao or "")
    (y,) = a.classificar_arquivo(_doc(26, "t"), COMPRA)
    (z,) = a.classificar_arquivo(_doc(26, "t"), COMPRA)
    (w,) = a.classificar_arquivo(_doc(26, "t", url="https://pncp.gov.br/x/10"), COMPRA)
    assert y.hash_conteudo == z.hash_conteudo != w.hash_conteudo


def test_ata_e_contratos_ca2() -> None:
    ata = _j("atas_33663683000116_2024_1446.json")["data"][0]
    x = a.ato_de_ata(ata)
    assert x is not None
    assert (x.tipo, x.numero, x.data_ato, x.confianca) == (
        "ata_registro_precos",
        "00031",
        dt.date(2024, 12, 17),
        "certa",
    )
    assert x.id_externo == "ata:33663683000116-1-001446/2024-000001"
    assert (a.ato_de_ata(ata | {"cancelado": True}) or x).observacao == "cancelada no PNCP"

    cs = _j("contratos_33663683000116_2024_1446.json")["data"]
    r = [a.ato_de_contrato(c, "33663683000116") for c in cs]
    assert r[0] is not None and r[0].tipo == "empenho"
    assert r[0].id_externo == "contrato:33663683000116-2-000834/2024"
    assert r[1] is None  # adesão: outro órgão

    cs = _j("contratos_10882594000165_2024_537.json")["data"]
    assert a.ato_de_contrato(cs[0], "10882594000165").tipo == "contrato"
    assert a.ato_de_contrato(cs[0] | {"tipoPessoa": "PF"}, "10882594000165") is None


def test_casamento_manual() -> None:
    (x,) = a.classificar_arquivo(_doc(26, "t"), COMPRA)
    m = a.Manual("homologacao", None, "01/2024", dt.date(2024, 1, 1))
    assert not a.casa_manual(x, m)
    assert a.casa_manual(x, a.Manual("homologacao", None, None, dt.date(2024, 5, 2)))
    assert not a.casa_manual(
        x, a.Manual("homologacao", None, None, dt.date(2024, 5, 3))
    )  # sem +-1 dia
    assert not a.casa_manual(x, a.Manual("contrato", None, None, dt.date(2024, 5, 2)))
    ata = a.ato_de_ata(_j("atas_33663683000116_2024_1446.json")["data"][0])
    assert a.casa_manual(ata, a.Manual("ata_registro_precos", None, "31", dt.date(2020, 1, 1)))


def test_link_so_pncp_https() -> None:
    def link(u: str) -> str | None:
        return a.classificar_arquivo(_doc(26, "t", url=u), COMPRA)[0].link_publico

    assert link("https://pncp.gov.br/x") and link("https://www.pncp.gov.br/x")
    assert link("http://pncp.gov.br/x") is None
    assert link("https://evil.com/pncp.gov.br") is None
    assert link("https://pncp.gov.br.evil.com/x") is None
    assert link("https://[::1") is None


def test_fornecedor_so_pj() -> None:
    c = _j("contratos_10882594000165_2024_537.json")["data"][0]
    assert a.ato_de_contrato(c, "10882594000165") is not None
    for v in ("PE", None, ""):
        assert a.ato_de_contrato(c | {"tipoPessoa": v}, "10882594000165") is None
    assert (
        a.ato_de_contrato({k: v for k, v in c.items() if k != "tipoPessoa"}, "10882594000165")
        is None
    )


def test_casa_manual_numeros_divergentes() -> None:
    ata = a.ato_de_ata(_j("atas_33663683000116_2024_1446.json")["data"][0])
    assert ata is not None
    assert not a.casa_manual(ata, a.Manual("ata_registro_precos", None, "99", ata.data_ato))
    assert a.casa_manual(ata, a.Manual("ata_registro_precos", None, None, ata.data_ato))


def test_malformado_nao_levanta() -> None:
    assert a.classificar_arquivo({"tipoDocumentoId": 26}, COMPRA) == []
    assert a.classificar_arquivo(_doc(26, "t", dataPublicacaoPncp="xx"), COMPRA) == []
    assert a.ato_de_ata({}) is None
    assert a.ato_de_contrato({"orgaoEntidade": {"cnpj": "1"}, "tipoPessoa": "PJ"}, "1") is None


def test_link_recusa_truques_de_parser() -> None:
    _link = a._link
    assert _link("https://pncp.gov.br/a/b?x=1") == "https://pncp.gov.br/a/b?x=1"
    assert _link("https://PNCP.gov.br/a#frag") == "https://pncp.gov.br/a"
    for ruim in [
        "https://evil.com\\@pncp.gov.br/x",
        "https://user@pncp.gov.br/x",
        "https://pncp.gov.br:8443/x",
        "https://pncp.gov.br/x y",
        "http://pncp.gov.br/x",
        "javascript:alert(1)",
        "https://pncp.gov.br.evil.com/x",
        None,
    ]:
        assert _link(ruim) is None
