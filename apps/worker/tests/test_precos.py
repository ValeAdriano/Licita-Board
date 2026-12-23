from dataclasses import replace
from decimal import Decimal as D

import pytest

from worker.rules.precos import (
    Disputa,
    Entrada,
    ErroPreco,
    Linha,
    arredondar,
    calcular,
    calcular_cenario,
    empate_ficto,
    estatistica_historico,
    fora_de_ordem,
    hash_insumos,
)


def custo(v: str, forma: str = "por_unidade") -> Linha:
    return Linha("custo", forma, D(v))


def pct(v: str) -> Linha:
    return Linha("percentual", percentual=D(v))


def entrada(**kw: object) -> Entrada:
    base: dict[str, object] = {
        "quantidade": D(10), "linhas": (custo("100"),), "margem_desejada_pct": D(20), "margem_minima_pct": D(10),
    }  # fmt: skip
    base.update(kw)
    return Entrada(**base)  # type: ignore[arg-type]


def test_preco_com_margem_sobre_o_preco() -> None:
    r = calcular(entrada())
    assert r.custo_direto_unit == D("100.000000")
    assert r.preco_oferta_unit == D("125.00")  # 100 / (1 - 0,20)
    assert r.preco_minimo_unit == D(
        "111.12"
    )  # 100 / 0,9 = 111,111...: arredonda PARA CIMA (cobre o custo)
    assert r.total_proposta == D("1250.00")
    assert r.margem_bruta_pct == D("20.0000")
    assert r.margem_liquida_pct == D("20.0000")


def test_percentuais_sobre_o_preco_entram_no_divisor() -> None:
    r = calcular(entrada(linhas=(custo("100"), pct("6"), pct("4")), margem_desejada_pct=D(10)))
    assert r.percentuais_sobre_preco == D("10.0000")
    assert r.preco_oferta_unit == D("125.00")  # 100 / (1 - 0,10 - 0,10)
    assert r.margem_bruta_pct == D("20.0000")
    assert r.margem_liquida_pct == D("10.0000")  # a margem líquida volta ao desejado: a conta fecha


def test_custo_do_lote_divide_pela_quantidade_e_alterar_quantidade_atualiza_os_totais() -> None:
    linhas = (custo("50"), custo("500", "total_lote"))
    r10 = calcular(entrada(linhas=linhas, margem_desejada_pct=D(0), margem_minima_pct=D(0)))
    assert r10.custo_direto_unit == D("100.000000")
    r20 = calcular(
        entrada(linhas=linhas, quantidade=D(20), margem_desejada_pct=D(0), margem_minima_pct=D(0))
    )
    assert r20.custo_direto_unit == D("75.000000")  # o lote rateia por mais unidades
    assert r20.total_proposta == D("1500.00")
    assert r10.total_proposta == D("1000.00")


def test_preco_proposto_prevalece_e_abaixo_do_minimo_e_sinalizado() -> None:
    r = calcular(entrada(preco_proposto=D("105")))
    assert r.preco_final_unit == D("105.00")
    assert r.abaixo_do_minimo is True
    assert r.total_proposta == D("1050.00")
    assert calcular(entrada(preco_proposto=D("112"))).abaixo_do_minimo is False


def test_total_e_quantidade_vezes_unitario_arredondado() -> None:
    r = calcular(
        entrada(
            quantidade=D("3"),
            linhas=(custo("33.333"),),
            margem_desejada_pct=D(0),
            margem_minima_pct=D(0),
        )
    )
    assert r.preco_final_unit == D("33.33")  # unitário arredondado a 2 casas
    assert r.total_proposta == D("99.99")  # 3 × 33,33, e não 3 × 33,333


@pytest.mark.parametrize(
    ("valor", "casas", "modo", "esperado"),
    [
        ("1.005", 2, "half_up", "1.01"),  # sem erro de ponto flutuante: 1,005 arredonda para 1,01
        ("1.005", 2, "truncar", "1.00"),
        ("2.5555", 3, "half_up", "2.556"),
        ("2.5559", 3, "truncar", "2.555"),
        ("0.9999995", 6, "half_up", "1.000000"),
    ],
)
def test_arredondamento_por_edital(valor: str, casas: int, modo: str, esperado: str) -> None:
    assert arredondar(D(valor), casas, modo) == D(esperado)


def test_casas_e_modo_invalidos() -> None:
    with pytest.raises(ErroPreco):
        arredondar(D(1), 1, "half_up")
    with pytest.raises(ErroPreco):
        arredondar(D(1), 7, "half_up")
    with pytest.raises(ErroPreco):
        arredondar(D(1), 2, "banqueiro")


def test_diferenca_para_o_estimado_e_inexequibilidade_parametrizada() -> None:
    r = calcular(entrada(valor_estimado_unit=D("200"), limite_inexequivel_pct=D("70")))
    assert r.diferenca_estimado_pct == D("-37.5000")  # 125 contra 200
    assert r.risco_inexequivel == "RISCO"  # 125 < 70% de 200 = 140
    assert (
        calcular(
            entrada(valor_estimado_unit=D("150"), limite_inexequivel_pct=D("70"))
        ).risco_inexequivel
        == "OK"
    )
    assert (
        calcular(entrada(valor_estimado_unit=D("200"))).risco_inexequivel == "NAO_PARAMETRIZADO"
    )  # sem critério, nada é suposto
    assert calcular(entrada()).diferenca_estimado_pct is None


def test_entradas_invalidas() -> None:
    with pytest.raises(ErroPreco):
        calcular(entrada(quantidade=D(0)))
    with pytest.raises(ErroPreco):
        calcular(entrada(margem_desejada_pct=D(-1)))
    with pytest.raises(ErroPreco):
        calcular(
            entrada(linhas=(custo("100"), pct("90")), margem_desejada_pct=D(10))
        )  # 90 + 10 = 100%
    with pytest.raises(ErroPreco):
        calcular(entrada(linhas=(Linha("percentual", percentual=None),)))
    with pytest.raises(ErroPreco):
        calcular(entrada(linhas=(Linha("custo", "por_unidade", D(-1)),)))
    with pytest.raises(ErroPreco):
        calcular(entrada(linhas=(Linha("custo", "mensal", D(1)),)))
    with pytest.raises(ErroPreco):
        calcular(entrada(linhas=(Linha("imposto", valor=D(1)),)))


def test_sem_linhas_de_custo_o_preco_e_zero_e_nao_divide_por_zero() -> None:
    r = calcular(entrada(linhas=()))
    assert r.preco_final_unit == D("0.00")
    assert r.margem_bruta_pct == D("0.0000")


def test_empate_ficto() -> None:
    assert empate_ficto(D("1000.00"), D("1050.00"), D(5)) == (
        True,
        D("1050.00"),
    )  # exatamente no limite
    assert empate_ficto(D("1000.00"), D("1050.01"), D(5)) == (False, D("1050.00"))
    assert empate_ficto(D("1000.00"), D("999.99"), D(5))[0] is False  # já é a melhor
    assert empate_ficto(D("1000.00"), D("1000.00"), D(5))[0] is False  # igual: não é "acima"
    assert empate_ficto(D("1000.00"), D("1090.00"), D(10))[0] is True
    with pytest.raises(ErroPreco):
        empate_ficto(D(0), D(1), D(5))
    with pytest.raises(ErroPreco):
        empate_ficto(D(1), D(1), D(-5))


def test_estatistica_historico_mesma_unidade_e_unidades_diferentes() -> None:
    assert estatistica_historico([]) is None
    assert estatistica_historico([(None, "UN"), (D("-1"), "UN")]) is None
    # Unidades diferentes -> None (RF-07.13)
    assert estatistica_historico([(D("10"), "UN"), (D("20"), "CX")]) is None

    # Mediana discreta (percentile_disc(0.5)) com n par e ímpar e diferença contra nosso preço
    est_impar = estatistica_historico(
        [(D("800"), "un"), (D("700"), "UN"), (D("900"), None)],
        nosso_preco_unit=D("770"),
    )
    assert est_impar is not None
    assert (
        est_impar.n,
        est_impar.minimo,
        est_impar.mediana,
        est_impar.maximo,
        est_impar.unidade,
    ) == (
        3,
        D("700.0000"),
        D("800.0000"),
        D("900.0000"),
        "UN",
    )
    assert est_impar.diferenca_nosso_pct == D("-3.7500")

    est_par = estatistica_historico(
        [(D("100"), "KG"), (D("200"), "kg"), (D("300"), "KG"), (D("400"), "KG")]
    )
    assert est_par is not None
    assert est_par.mediana == D("200.0000")  # (4 - 1) // 2 = índice 1, valor real da amostra
    assert est_par.diferenca_nosso_pct is None


def test_cenario_repete_a_conta_da_precificacao_para_o_mesmo_preco() -> None:
    # CA-13: mesmo preço, mesmo número, inclusive no arredondamento e no corte
    for modo, preco in (("half_up", "118.335"), ("truncar", "118.339"), ("half_up", "105")):
        e = entrada(linhas=(custo("100"), pct("3")), modo=modo, valor_estimado_unit=D(200))
        r = calcular(entrada(**{**e.__dict__, "preco_proposto": D(preco)}))
        c = calcular_cenario(e, D(preco), Disputa())
        assert (c.preco_unit, c.total, c.margem_bruta_pct, c.margem_liquida_pct) == (
            r.preco_final_unit,
            r.total_proposta,
            r.margem_bruta_pct,
            r.margem_liquida_pct,
        )
        assert (c.diferenca_estimado_pct, c.abaixo_do_minimo, c.risco_inexequivel) == (
            r.diferenca_estimado_pct,
            r.abaixo_do_minimo,
            r.risco_inexequivel,
        )
    assert calcular_cenario(e, D("105"), Disputa()).abaixo_do_minimo is True


def test_cenario_abaixo_do_autorizado_so_com_minimo_aprovado() -> None:
    assert calcular_cenario(entrada(), D(120), Disputa()).abaixo_do_autorizado is None
    assert (
        calcular_cenario(entrada(), D(120), Disputa(), None, D("120.00")).abaixo_do_autorizado
        is False
    )
    assert (
        calcular_cenario(entrada(), D("119.99"), Disputa(), None, D(120)).abaixo_do_autorizado
        is True
    )


def test_empate_do_cenario_nas_duas_bases() -> None:
    # CA-16: 10 unidades, melhor oferta de 100 por unidade (1.000 no total), 5%: limite 1.050 no total, 105 por unidade
    me = Disputa(me_epp=True, percentual_empate=D(5))
    c = calcular_cenario(entrada(), D(105), me, D(100))
    assert (c.empate_ficto, c.empate_limite_unit, c.cobre_melhor_oferta) == (
        "com_direito",
        D("105.00"),
        False,
    )
    total = Disputa(base="total", me_epp=True, percentual_empate=D(5))
    assert calcular_cenario(entrada(), D(105), total, D(1000)) == c
    acima = calcular_cenario(entrada(), D("105.01"), me, D(100))
    assert (acima.empate_ficto, acima.empate_limite_unit) == ("sem_direito", D("105.00"))
    cobre = calcular_cenario(entrada(), D("99.99"), me, D(100))
    assert (cobre.empate_ficto, cobre.cobre_melhor_oferta) == ("sem_direito", True)
    igual = calcular_cenario(entrada(), D(100), me, D(100))
    assert (igual.empate_ficto, igual.cobre_melhor_oferta) == ("sem_direito", False)
    # o limite unitário é cortado: 3 × 35,01 = 105,03 passaria de 105,02
    e3 = entrada(quantidade=D(3))
    c3 = calcular_cenario(e3, D(35), Disputa("total", True, D(5)), D("100.02"))
    assert c3.empate_limite_unit == D("35.00")


def test_empate_do_cenario_nunca_supoe_parametro() -> None:
    assert calcular_cenario(entrada(), D(105), Disputa(), D(100)).empate_ficto == "nao_me_epp"
    me = Disputa(me_epp=True)
    assert calcular_cenario(entrada(), D(105), me).empate_ficto == "sem_melhor_oferta"
    assert calcular_cenario(entrada(), D(105), me, D(0)).empate_ficto == "sem_melhor_oferta"
    sem = calcular_cenario(entrada(), D(105), me, D(100))
    assert (sem.empate_ficto, sem.empate_limite_unit, sem.cobre_melhor_oferta) == (
        "nao_parametrizado",
        None,
        False,
    )


def test_cenario_invalido() -> None:
    with pytest.raises(ErroPreco):
        calcular_cenario(entrada(), D(-1), Disputa())
    with pytest.raises(ErroPreco):
        calcular_cenario(entrada(), D(1), Disputa(base="lote"))
    with pytest.raises(ErroPreco):  # divisor <= 0 continua recusado
        calcular_cenario(entrada(linhas=(custo("1"), pct("95"))), D(1), Disputa())


@pytest.mark.parametrize(
    ("precos", "esperado"),
    [
        ({}, False),
        ({"inicial": 120, "alvo": 110, "minimo_autorizado": 100, "pos_negociacao": 100}, False),
        ({"inicial": 109, "alvo": 110}, True),
        ({"inicial": 99, "minimo_autorizado": 100}, True),
        ({"alvo": 99, "minimo_autorizado": 100}, True),
        ({"pos_negociacao": 99, "minimo_autorizado": 100}, True),
        ({"pos_negociacao": 130, "inicial": 120}, False),
    ],
)
def test_ordem_dos_cenarios(precos: dict[str, int], esperado: bool) -> None:
    assert fora_de_ordem({k: D(v) for k, v in precos.items()}) is esperado


def test_hash_dos_insumos() -> None:
    base = entrada(linhas=(custo("100"), pct("3")))
    h = hash_insumos(base)
    assert len(h) == 64
    # mesma conta, mesmo hash: ordem das linhas, zeros à direita e preço proposto não contam
    assert hash_insumos(entrada(linhas=(pct("3.0000"), custo("100.00")))) == h
    assert hash_insumos(entrada(linhas=base.linhas, preco_proposto=D(9))) == h
    mudancas: list[dict[str, object]] = [
        {"linhas": (custo("100.01"), pct("3"))}, {"quantidade": D(11)}, {"margem_minima_pct": D(9)}, {"margem_desejada_pct": D(21)},
        {"casas": 3}, {"modo": "truncar"}, {"valor_estimado_unit": D(1)}, {"limite_inexequivel_pct": D(1)},
    ]  # fmt: skip
    for m in mudancas:
        assert hash_insumos(entrada(**{"linhas": base.linhas, **m})) != h


@pytest.mark.parametrize("preco", ["0.01", "999999999999"])
def test_resultado_que_nao_cabe_no_banco_e_erro_deste_cenario(preco: str) -> None:
    caro = Entrada(
        D(100),
        (Linha("custo", forma="por_unidade", valor=D(50_000)),),
        D(0),
        D(0),
        valor_estimado_unit=D("0.01"),
    )
    with pytest.raises(ErroPreco, match="fora da faixa"):
        calcular_cenario(caro, D(preco), Disputa())
    with pytest.raises(ErroPreco, match="fora da faixa"):  # melhor oferta digitada com zeros a mais
        calcular_cenario(
            replace(caro, valor_estimado_unit=None),
            D(60_000),
            Disputa(me_epp=True, percentual_empate=D(5)),
            D("999999999999"),
        )


@pytest.mark.parametrize(
    ("preco", "melhor", "cobre", "empate"),
    [
        ("1.2340", "1.2340", False, "sem_direito"),  # iguais
        ("1.2345", "1.2345", False, "sem_direito"),
        ("1.2957", "1.2340", False, "com_direito"),  # exatamente no limite de 5%
        ("1.2958", "1.2340", False, "sem_direito"),
        ("1.2339", "1.2340", True, "sem_direito"),
    ],
)
def test_disputa_por_unidade_compara_unitario_e_nao_o_total_arredondado(
    preco: str, melhor: str, cobre: bool, empate: str
) -> None:
    e = Entrada(D(33), (Linha("custo", forma="por_unidade", valor=D("0.5")),), D(0), D(0), casas=4)
    r = calcular_cenario(e, D(preco), Disputa(me_epp=True, percentual_empate=D(5)), D(melhor))
    assert (r.cobre_melhor_oferta, r.empate_ficto, r.empate_limite_unit) == (
        cobre,
        empate,
        (D(melhor) * D("1.05")).quantize(D("0.0001"), rounding="ROUND_DOWN"),
    )
