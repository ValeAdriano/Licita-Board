"""Regras da importação da planilha da agenda (Fase 05, RF-05.13). Dados fictícios."""

import time
from datetime import UTC, date, datetime
from decimal import Decimal

import pytest

from worker.rules.alertas import FUSO
from worker.rules.planilha_agenda import (
    _BR,
    Avaliacao,
    Edital,
    Linha,
    Resultado,
    aberturas_divergentes,
    avaliar,
    casar,
    chave_numero,
    interpretar,
    ler_data,
    ler_dinheiro,
    sugerir_mapeamento,
)

CNPJ = "12345678000195"
EMPRESA = "11222333000181"
ABERTURA = datetime(2026, 12, 20, 13, 0, tzinfo=UTC)  # 10:00 em Brasília


def _edital(**k: object) -> Edital:
    base: dict[str, object] = {
        "id": "e1", "id_externo": f"{CNPJ}-1-000298/2026", "cnpj_orgao": CNPJ,
        "orgao": "Município de Exemplo", "numero": "12/2026", "modalidade": "Pregão - Eletrônico", "processo": "PA 77/2026", "ano_publicacao": 2026,
        "abertura": ABERTURA, "itens": {1: "i1", 2: "i2"},
    }  # fmt: skip
    return Edital(**(base | k))  # type: ignore[arg-type]


def test_sugere_colunas_pelo_nome_e_nao_usa_a_mesma_duas_vezes() -> None:
    cab = [
        "Órgão",
        "Nº Edital",
        "CNPJ do Órgão",
        "Data de Abertura",
        "Item",
        "Link PNCP",
        "Obs.",
        "",
        "Cor",
    ]
    assert sugerir_mapeamento(cab) == {
        "orgao": 0, "numero_edital": 1, "cnpj_orgao": 2, "abertura": 3, "item": 4, "link_pncp": 5, "observacoes": 6,
    }  # fmt: skip
    m = sugerir_mapeamento(["CNPJ Empresa", "CNPJ", "Link do Portal", "Portal"])
    assert m == {"cnpj_empresa": 0, "cnpj_orgao": 1, "link_disputa": 2, "portal": 3}


@pytest.mark.parametrize(
    ("texto", "esperado"),
    [("Pregão Eletrônico nº 012/2026", ("12", 2026)), ("12-2026", ("12", 2026)), ("0012", ("12", None)),
     ("sem número", None), ("12 e 13", None), ("Processo 345/2026 - PE 12/2026", None), ("PE 12/2026 (12/2026)", ("12", 2026)), ("9" * 101, None)],
)  # fmt: skip
def test_chave_do_numero(texto: str, esperado: object) -> None:
    assert chave_numero(texto) == esperado


def test_data_sem_hora_nao_inventa_meia_noite() -> None:
    assert ler_data("20/12/2026") == (date(2026, 12, 20), None)
    assert ler_data("20/12/26 10h30") == (
        date(2026, 12, 20),
        datetime(2026, 12, 20, 10, 30, tzinfo=FUSO),
    )
    assert ler_data("20/12/2026 às 9:05") == (
        date(2026, 12, 20),
        datetime(2026, 12, 20, 9, 5, tzinfo=FUSO),
    )
    assert ler_data("2026-12-20T10:00") == (
        date(2026, 12, 20),
        datetime(2026, 12, 20, 10, 0, tzinfo=FUSO),
    )
    for ruim in (
        "31/02/2026",
        "amanhã",
        "12/2026",
        "20/12/2026 25:00",
        "20/12/2026" + " " * 50 + "x",
    ):
        assert ler_data(ruim) is None
    # sem o corte de tamanho a expressão também não pode explodir com espaços
    inicio = time.monotonic()
    assert _BR.match("20/12/2026" + " " * 200_000 + "x") is None
    assert time.monotonic() - inicio < 1


@pytest.mark.parametrize(
    ("texto", "valor"),
    [("R$ 1.234,56", "1234.56"), ("1.234", "1234"), ("1234,5", "1234.5"), ("12.50", "12.50"), ("0", "0"),
     ("1.23.4", None), ("dez", None), ("-5", None), ("1,23456", None), ("9" * 15, None)],
)  # fmt: skip
def test_dinheiro_brasileiro(texto: str, valor: str | None) -> None:
    assert ler_dinheiro(texto) == (Decimal(valor) if valor is not None else None)


def test_linha_com_erros_diz_todos_os_motivos() -> None:
    mapa = {"numero_edital": 0, "abertura": 1, "item": 2, "valor_unitario": 3, "cnpj_orgao": 4}
    r = interpretar(["2026-12-01", "ontem", "A", "x", "123456789012345"], mapa)
    assert len(r.erros) == 5
    assert "virou data" in " ".join(r.erros)
    assert "virou data" in interpretar(["01/03/2026"], {"numero_edital": 0}).erros[0]


def test_linha_sem_identificacao_do_orgao_e_recusada() -> None:
    assert "só o número" in interpretar(["12/2026"], {"numero_edital": 0}).erros[0]
    assert "sem número" in interpretar(["", "Município"], {"numero_edital": 0, "orgao": 1}).erros[0]


def test_cnpj_que_perdeu_o_zero_e_textos_longos() -> None:
    r = interpretar(
        ["12/2026", "1234567000195", "M" * 200, "ftp://x", "https://outro.exemplo/1"],
        {"numero_edital": 0, "cnpj_orgao": 1, "marca": 2, "link_disputa": 3, "link_pncp": 4},
    )
    assert r.cnpj_orgao == "01234567000195"
    letras = interpretar(["12/2026", "12.abc.345/01de-35"], {"numero_edital": 0, "cnpj_orgao": 1})
    assert letras.cnpj_orgao == "12ABC34501DE35"
    assert r.marca == "M" * 120
    assert r.link_disputa is None and r.link_pncp is None
    assert not r.erros and len(r.avisos) == 4  # links, corte e marca sem item


def test_casa_por_link_por_cnpj_e_por_nome_do_orgao() -> None:
    ed = [
        _edital(),
        _edital(id="e2", id_externo=f"{CNPJ}-1-000299/2026", numero="13/2026", itens={}),
    ]
    link = interpretar(
        [f"https://pncp.gov.br/app/editais/{CNPJ}/2026/298"], {"link_pncp": 0}
    )  # sequencial sem zeros
    assert casar(link, ed)[0] is ed[0]
    assert (
        casar(interpretar(["013/2026", CNPJ], {"numero_edital": 0, "cnpj_orgao": 1}), ed)[0]
        is ed[1]
    )
    nome = interpretar(["12/2026", "MUNICIPIO DE EXEMPLO"], {"numero_edital": 0, "orgao": 1})
    assert casar(nome, ed)[0] is ed[0]


def test_casa_pelo_processo_quando_nao_ha_numero() -> None:
    mapa = {"processo": 0, "cnpj_orgao": 1, "marca": 2}
    r = interpretar(["pa-77/2026", CNPJ, "Marca X"], mapa)
    assert casar(r, [_edital()])[0] is not None
    assert "só entram com o número do item" in r.avisos[0]
    assert casar(interpretar(["78/2026", CNPJ, ""], mapa), [_edital(processo=None)])[0] is None


def test_nao_escolhe_entre_dois_nem_casa_ano_diferente() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1}
    dois = [_edital(), _edital(id="e2", id_externo="manual:x")]
    assert "mais de um" in (casar(interpretar(["12/2026", CNPJ], mapa), dois)[1] or "")
    assert "não encontrado" in (casar(interpretar(["12/2025", CNPJ], mapa), [_edital()])[1] or "")
    # edital sem ano no número: vale o ano da publicação
    sem_ano = _edital(numero="12")
    assert casar(interpretar(["12/2026", CNPJ], mapa), [sem_ano])[0] is sem_ano
    assert casar(interpretar(["12/2025", CNPJ], mapa), [sem_ano])[0] is None


def _avaliar(celulas: list[str], mapa: dict[str, int], **k: object) -> object:
    args: dict[str, object] = {"acompanhados": set(), "itens_acompanhados": set(), "vistos": set()}
    return avaliar(interpretar(celulas, mapa), [k.pop("edital", _edital())], EMPRESA, **(args | k))  # type: ignore[arg-type,list-item]


def test_nova_duplicada_repetida_e_item_inexistente() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1, "item": 2}
    vistos: set[tuple[str, str | None]] = set()
    a = _avaliar(["12/2026", CNPJ, "1"], mapa, vistos=vistos)
    assert (a.resultado, a.edital_id, a.item_id) == (Resultado.NOVA, "e1", "i1")  # type: ignore[attr-defined]
    b = _avaliar(["12/2026", CNPJ, "1"], mapa, vistos=vistos)
    assert b.resultado == Resultado.DUPLICADA and "repetida" in b.motivos[0]  # type: ignore[attr-defined]
    # edital já acompanhado, item novo: a linha só acrescenta o item
    c = _avaliar(["12/2026", CNPJ, "2"], mapa, acompanhados={"e1"}, itens_acompanhados={"i1"})
    assert c.resultado == Resultado.NOVA  # type: ignore[attr-defined]
    d = _avaliar(["12/2026", CNPJ, ""], mapa, acompanhados={"e1"})
    assert d.resultado == Resultado.DUPLICADA and "já está" in d.motivos[0]  # type: ignore[attr-defined]
    e = _avaliar(["12/2026", CNPJ, "9"], mapa)
    assert e.resultado == Resultado.INCONSISTENTE and "item 9" in e.motivos[0]  # type: ignore[attr-defined]


def test_linha_de_outra_empresa_nao_entra() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1, "cnpj_empresa": 2}
    r = _avaliar(["12/2026", CNPJ, "99888777000166"], mapa)
    assert r.resultado == Resultado.INCONSISTENTE and "outra empresa" in r.motivos[0]  # type: ignore[attr-defined]
    assert _avaliar(["12/2026", CNPJ, EMPRESA], mapa).resultado == Resultado.NOVA  # type: ignore[attr-defined]


def test_abertura_diferente_so_avisa_e_a_do_edital_vale() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1, "abertura": 2}
    assert _avaliar(["Pregão 12/2026", CNPJ, "20/12/2026 10:00"], mapa).motivos == []  # type: ignore[attr-defined]
    assert _avaliar(["Pregão 12/2026", CNPJ, "20/12/2026"], mapa).motivos == []  # type: ignore[attr-defined]
    r = _avaliar(["Pregão 12/2026", CNPJ, "21/12/2026 10:00"], mapa)
    assert r.resultado == Resultado.NOVA and "20/12/2026 10:00" in r.motivos[0]  # type: ignore[attr-defined]
    sem = _edital(abertura=None)
    assert "a confirmar" in _avaliar(["Pregão 12/2026", CNPJ, "21/12/2026 10:00"], mapa, edital=sem).motivos[0]  # type: ignore[attr-defined]  # fmt: skip
    assert (
        "sem horário"
        in _avaliar(["Pregão 12/2026", CNPJ, "21/12/2026"], mapa, edital=sem).motivos[0]
    )  # type: ignore[attr-defined]


def test_numero_sem_ano_avisa_e_modalidade_escrita_tem_de_bater() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1}
    r = _avaliar(["Pregão 12", CNPJ], mapa)
    assert r.resultado == Resultado.NOVA and "não deu para comparar o ano" in r.motivos[0]  # type: ignore[attr-defined]
    assert casar(interpretar(["PREGÃO nº 12/2026", CNPJ], mapa), [_edital()])[0] is not None
    outra = interpretar(["Concorrência 12/2026", CNPJ], mapa)
    assert casar(outra, [_edital()])[0] is None
    assert (
        casar(outra, [_edital(modalidade=None)])[0] is not None
    )  # sem modalidade no edital, não há o que comparar


def test_edital_ja_acompanhado_avisa_que_a_abertura_nao_entra() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1, "abertura": 2, "item": 3}
    r = _avaliar(
        ["Pregão 12/2026", CNPJ, "21/12/2026 10:00", "2"],
        mapa,
        edital=_edital(abertura=None),
        acompanhados={"e1"},
    )
    assert r.resultado == Resultado.NOVA and "não é aplicada" in r.motivos[0]  # type: ignore[attr-defined]


def test_linhas_do_mesmo_edital_tem_de_concordar_na_abertura() -> None:
    mapa = {"abertura": 0}

    def grupo(*datas: str) -> list[tuple[Linha, Avaliacao]]:
        return [
            (interpretar([d], mapa), Avaliacao(Resultado.NOVA, [], "e1", f"i{i}"))
            for i, d in enumerate(datas)
        ]

    for divergentes in (
        ("21/12/2026 10:00", "21/12/2026 11:00"),
        ("21/12/2026", "", "22/12/2026 10:00"),
    ):
        g = grupo(*divergentes)
        aberturas_divergentes(g, set())
        assert {a.resultado for _, a in g} == {Resultado.INCONSISTENTE}
        assert "aberturas diferentes" in g[0][1].motivos[0]
    # concordam: a data vale para todas, mesmo que só a última linha traga o horário
    g = grupo("", "21/12/2026", "21/12/2026 10:00")
    aberturas_divergentes(g, set())
    assert {x.abertura for x, _ in g} == {datetime(2026, 12, 21, 10, 0, tzinfo=FUSO)}
    assert {a.resultado for _, a in g} == {Resultado.NOVA}
    # edital que já está na agenda: a data não é aplicada, então não há o que conferir
    g = grupo("21/12/2026 10:00", "22/12/2026 10:00")
    aberturas_divergentes(g, {"e1"})
    assert {a.resultado for _, a in g} == {Resultado.NOVA}


def test_ponto_de_milhar_faz_parte_do_numero() -> None:
    assert chave_numero("90.012/2026") == ("90012", 2026)
    assert chave_numero("PE nº 1.234/2026") == ("1234", 2026)
    assert chave_numero("90.012") == ("90012", None)
    assert chave_numero("01.02/2026") is None  # não é milhar: não adivinha
    mapa = {"numero_edital": 0, "cnpj_orgao": 1}
    assert _avaliar(["90.012/2026", CNPJ], mapa).resultado == Resultado.INCONSISTENTE  # type: ignore[attr-defined]
    assert _avaliar(["90012/2026", CNPJ], mapa, edital=_edital(numero="90.012/2026")).resultado == Resultado.NOVA  # type: ignore[attr-defined]  # fmt: skip


def test_modalidade_por_sigla_ou_coluna_propria() -> None:
    mapa = {"numero_edital": 0, "cnpj_orgao": 1}
    for outra in ("DL 12/2026", "TP 12/2026", "Dispensa 12/2026"):
        assert _avaliar([outra, CNPJ], mapa).resultado == Resultado.INCONSISTENTE  # type: ignore[attr-defined]
    assert _avaliar(["PE12/2026", CNPJ], mapa).motivos == []  # type: ignore[attr-defined]
    com_coluna = mapa | {"modalidade": 2}
    assert _avaliar(["12/2026", CNPJ, "Dispensa"], com_coluna).resultado == Resultado.INCONSISTENTE  # type: ignore[attr-defined]
    assert _avaliar(["12/2026", CNPJ, "Pregão Eletrônico"], com_coluna).motivos == []  # type: ignore[attr-defined]
    r = _avaliar(["CC 12/2026", CNPJ], mapa)  # sigla ambígua: entra, mas avisa
    assert r.resultado == Resultado.NOVA and "comparar a modalidade" in r.motivos[0]  # type: ignore[attr-defined]


def test_orgao_so_pelo_nome_avisa_com_municipio_e_uf() -> None:
    ed = _edital(municipio="Bom Jesus", uf="PI")
    r = _avaliar(
        ["Pregão 12/2026", "Município de Exemplo"], {"numero_edital": 0, "orgao": 1}, edital=ed
    )
    assert r.resultado == Resultado.NOVA  # type: ignore[attr-defined]
    assert "(Bom Jesus/PI)" in r.motivos[0] and "o CNPJ do órgão" in r.motivos[0]  # type: ignore[attr-defined]


def test_link_que_contradiz_a_linha_nao_entra() -> None:
    link = f"https://pncp.gov.br/app/editais/{CNPJ}/2026/298"
    mapa = {"link_pncp": 0, "numero_edital": 1, "orgao": 2, "cnpj_orgao": 3}
    r = _avaliar([link, "99/2026", "", ""], mapa)
    assert r.resultado == Resultado.INCONSISTENTE and "diferente do número" in r.motivos[0]  # type: ignore[attr-defined]
    r = _avaliar([link, "12/2026", "", "11444777000161"], mapa)
    assert r.resultado == Resultado.INCONSISTENTE and "CNPJ do órgão" in r.motivos[0]  # type: ignore[attr-defined]
    r = _avaliar(
        [link, "12/2026", "Pref. de Exemplo", ""], mapa
    )  # nome abreviado é comum: só avisa
    assert r.resultado == Resultado.NOVA and "confira com o órgão" in r.motivos[0]  # type: ignore[attr-defined]


def test_zero_com_ponto_nao_e_milhar() -> None:
    assert ler_dinheiro("0.500") is None
    assert ler_dinheiro("1.500") == Decimal(1500)
