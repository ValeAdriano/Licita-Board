"""Formação de preços (Fase 07, spec §3). Código puro: só `Decimal`, sem I/O, sem relógio, SEM `float` (regra 14).

Preço para uma margem m: custo_direto_unit ÷ (1 − p − m/100), com p = soma dos percentuais sobre o preço (tributos,
comissão, despesas). Parâmetros tributários e percentuais do empate ficto/inexequibilidade vêm de fora: aqui nada é
suposto (🧾 contador, ⚖️ jurídico).
"""

import hashlib
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, replace
from decimal import ROUND_CEILING, ROUND_DOWN, ROUND_HALF_UP, Decimal

CEM = Decimal(100)
CENTAVOS = Decimal("0.01")


class ErroPreco(ValueError):
    """Entrada que não permite calcular (o job grava a mensagem para a pessoa corrigir)."""


MAX_PCT = Decimal(10) ** 7  # numeric(12,4), com folga para o arredondamento
MAX_TOTAL = Decimal(10) ** 13  # numeric(18,4)
MAX_UNIT = Decimal(10) ** 11  # numeric(18,6)
FORA_DA_FAIXA = "resultado fora da faixa: confira o preço, a quantidade e os custos"


@dataclass(frozen=True)
class Linha:
    """Custo (`por_unidade` ou `total_lote`) ou percentual sobre o preço."""

    tipo: str  # "custo" ou "percentual"
    forma: str | None = None  # "por_unidade" | "total_lote" (só custo)
    valor: Decimal | None = None
    percentual: Decimal | None = None


@dataclass(frozen=True)
class Entrada:
    quantidade: Decimal
    linhas: tuple[Linha, ...]
    margem_desejada_pct: Decimal
    margem_minima_pct: Decimal
    casas: int = 2  # casas do unitário exigidas pelo edital (2 a 6)
    modo: str = "half_up"  # "half_up" arredonda; "truncar" corta
    preco_proposto: Decimal | None = None
    valor_estimado_unit: Decimal | None = None
    limite_inexequivel_pct: Decimal | None = None


@dataclass(frozen=True)
class Resultado:
    custo_direto_unit: Decimal
    percentuais_sobre_preco: Decimal  # em %
    preco_minimo_unit: Decimal
    preco_oferta_unit: Decimal
    preco_final_unit: Decimal
    total_proposta: Decimal
    margem_bruta_pct: Decimal
    margem_liquida_pct: Decimal
    diferenca_estimado_pct: Decimal | None
    abaixo_do_minimo: bool
    risco_inexequivel: str  # "OK" | "RISCO" | "NAO_PARAMETRIZADO"


def _casas(n: int) -> Decimal:
    return Decimal(1).scaleb(-n)


def arredondar(valor: Decimal, casas: int, modo: str) -> Decimal:
    if not 2 <= casas <= 6:
        raise ErroPreco("as casas do unitário devem ficar entre 2 e 6")
    if modo not in ("half_up", "truncar"):
        raise ErroPreco("regra de arredondamento desconhecida")
    return valor.quantize(
        _casas(casas), rounding=ROUND_HALF_UP if modo == "half_up" else ROUND_DOWN
    )


def _preco(custo: Decimal, p: Decimal, margem_pct: Decimal) -> Decimal:
    divisor = Decimal(1) - p / CEM - margem_pct / CEM
    if divisor <= 0:
        raise ErroPreco("os percentuais sobre o preço somados à margem chegam a 100% ou mais")
    return custo / divisor


def calcular(e: Entrada) -> Resultado:
    if e.quantidade <= 0:
        raise ErroPreco("a quantidade deve ser maior que zero")
    for m in (e.margem_desejada_pct, e.margem_minima_pct):
        if m < 0:
            raise ErroPreco("margem não pode ser negativa")
    custo = Decimal(0)
    p = Decimal(0)
    for linha in e.linhas:
        if linha.tipo == "percentual":
            if linha.percentual is None or linha.percentual < 0:
                raise ErroPreco("percentual inválido")
            p += linha.percentual
        elif linha.tipo == "custo":
            if (
                linha.valor is None
                or linha.valor < 0
                or linha.forma not in ("por_unidade", "total_lote")
            ):
                raise ErroPreco("custo inválido")
            custo += linha.valor if linha.forma == "por_unidade" else linha.valor / e.quantidade
        else:
            raise ErroPreco("tipo de linha desconhecido")
    minimo = _preco(custo, p, e.margem_minima_pct).quantize(_casas(e.casas), rounding=ROUND_CEILING)
    oferta = arredondar(_preco(custo, p, e.margem_desejada_pct), e.casas, e.modo)
    final = (
        arredondar(e.preco_proposto, e.casas, e.modo) if e.preco_proposto is not None else oferta
    )
    total = (e.quantidade * final).quantize(CENTAVOS, rounding=ROUND_HALF_UP)
    bruta = ((final - custo) / final * CEM) if final > 0 else Decimal(0)
    liquida = bruta - p
    estimado = e.valor_estimado_unit
    diferenca = ((final - estimado) / estimado * CEM) if estimado else None
    if e.limite_inexequivel_pct is None or not estimado:
        risco = "NAO_PARAMETRIZADO"
    else:
        risco = "RISCO" if final < estimado * e.limite_inexequivel_pct / CEM else "OK"
    # o que não cabe nas colunas do banco é entrada errada: vira erro deste cálculo, não falha do job
    if (
        max(custo, minimo, oferta, final) >= MAX_UNIT
        or max(abs(bruta), abs(liquida), abs(diferenca or Decimal(0))) >= MAX_PCT
        or total >= MAX_TOTAL
    ):
        raise ErroPreco(FORA_DA_FAIXA)
    q4 = Decimal("0.0001")
    return Resultado(
        custo_direto_unit=custo.quantize(_casas(6), rounding=ROUND_HALF_UP),
        percentuais_sobre_preco=p.quantize(q4),
        preco_minimo_unit=minimo,
        preco_oferta_unit=oferta,
        preco_final_unit=final,
        total_proposta=total,
        margem_bruta_pct=bruta.quantize(q4, rounding=ROUND_HALF_UP),
        margem_liquida_pct=liquida.quantize(q4, rounding=ROUND_HALF_UP),
        diferenca_estimado_pct=None
        if diferenca is None
        else diferenca.quantize(q4, rounding=ROUND_HALF_UP),
        abaixo_do_minimo=final < minimo,
        risco_inexequivel=risco,
    )


def empate_ficto(
    melhor: Decimal, proposta_me_epp: Decimal, percentual: Decimal, passo: Decimal = CENTAVOS
) -> tuple[bool, Decimal]:
    """(há empate ficto, valor limite). ME/EPP até `percentual`% acima da melhor oferta tem direito a nova oferta.

    ⚖️ O percentual (5% no pregão, 10% nas demais modalidades, segundo o Prompt Mestre) é parâmetro: confirmar com o jurídico.
    Não há empate se a proposta da ME/EPP já é a melhor (menor ou igual). As duas na mesma base (unitário ou total); `passo` é a casa do limite.
    """
    if melhor <= 0 or percentual < 0:
        raise ErroPreco("valores inválidos para o empate ficto")
    limite = (melhor * (CEM + percentual) / CEM).quantize(passo, rounding=ROUND_DOWN)
    return melhor < proposta_me_epp <= limite, limite


@dataclass(frozen=True)
class Disputa:
    """O que vale para todos os cenários da precificação (spec 07 §9). `melhor_oferta` vem na base em que o edital julga."""

    base: str = "unitario"  # "unitario" | "total"
    me_epp: bool = False
    percentual_empate: Decimal | None = None  # ⚖️ parâmetro: nunca suposto


@dataclass(frozen=True)
class ResultadoCenario:
    preco_unit: Decimal
    total: Decimal
    margem_bruta_pct: Decimal
    margem_liquida_pct: Decimal
    diferenca_estimado_pct: Decimal | None
    abaixo_do_minimo: bool
    abaixo_do_autorizado: bool | None  # None: não há mínimo autorizado aprovado
    risco_inexequivel: str
    # "nao_me_epp" | "sem_melhor_oferta" | "nao_parametrizado" | "com_direito" | "sem_direito"
    empate_ficto: str
    empate_limite_unit: Decimal | None
    cobre_melhor_oferta: bool | None  # None: melhor oferta não informada


def calcular_cenario(
    e: Entrada,
    preco_unit: Decimal,
    disputa: Disputa,
    melhor_oferta: Decimal | None = None,
    minimo_autorizado: Decimal | None = None,
) -> ResultadoCenario:
    """O mesmo cálculo da precificação com outro preço unitário: custos e percentuais não mudam."""
    if preco_unit < 0:
        raise ErroPreco("preço não pode ser negativo")
    if disputa.base not in ("unitario", "total"):
        raise ErroPreco("base da disputa desconhecida")
    r = calcular(replace(e, preco_proposto=preco_unit))
    # na base em que o edital julga: comparar totais arredondados numa disputa por unidade erraria por centavos
    por_unidade = disputa.base == "unitario"
    proposta = r.preco_final_unit if por_unidade else r.total_proposta
    limite: Decimal | None = None
    if not disputa.me_epp:
        empate = "nao_me_epp"
    elif not melhor_oferta:
        empate = "sem_melhor_oferta"
    elif disputa.percentual_empate is None:
        empate = "nao_parametrizado"
    else:
        passo = _casas(e.casas) if por_unidade else CENTAVOS
        ha, limite = empate_ficto(melhor_oferta, proposta, disputa.percentual_empate, passo)
        empate = "com_direito" if ha else "sem_direito"
        if not por_unidade:  # para baixo: o unitário mostrado nunca passa do limite do total
            limite = (limite / e.quantidade).quantize(_casas(e.casas), rounding=ROUND_DOWN)
        if limite >= MAX_UNIT:
            raise ErroPreco(FORA_DA_FAIXA)
    return ResultadoCenario(
        preco_unit=r.preco_final_unit,
        total=r.total_proposta,
        margem_bruta_pct=r.margem_bruta_pct,
        margem_liquida_pct=r.margem_liquida_pct,
        diferenca_estimado_pct=r.diferenca_estimado_pct,
        abaixo_do_minimo=r.abaixo_do_minimo,
        abaixo_do_autorizado=None
        if minimo_autorizado is None
        else r.preco_final_unit < minimo_autorizado,
        risco_inexequivel=r.risco_inexequivel,
        empate_ficto=empate,
        empate_limite_unit=limite,
        cobre_melhor_oferta=proposta < melhor_oferta if melhor_oferta else None,
    )


def fora_de_ordem(precos: Mapping[str, Decimal]) -> bool:
    """Espera-se inicial ≥ alvo ≥ mínimo autorizado e pós-negociação ≥ mínimo autorizado. Só alerta: nunca bloqueia."""
    pares = (
        ("inicial", "alvo"),
        ("inicial", "minimo_autorizado"),
        ("alvo", "minimo_autorizado"),
        ("pos_negociacao", "minimo_autorizado"),
    )
    return any(precos[a] < precos[b] for a, b in pares if a in precos and b in precos)


def hash_insumos(e: Entrada) -> str:
    """SHA-256 do que define o custo e as margens. O preço proposto fica fora: cada cenário tem o seu."""

    def n(v: Decimal | None) -> str:
        return "" if v is None else f"{v.normalize():f}"

    linhas = sorted(
        f"{x.tipo}|{x.forma or ''}|{n(x.valor)}|{n(x.percentual)}" for x in e.linhas
    )  # a ordem das linhas não muda a conta
    partes = [
        n(e.quantidade), n(e.margem_desejada_pct), n(e.margem_minima_pct), str(e.casas), e.modo,
        n(e.valor_estimado_unit), n(e.limite_inexequivel_pct), *linhas,
    ]  # fmt: skip
    return hashlib.sha256("\n".join(partes).encode()).hexdigest()


@dataclass(frozen=True)
class EstatisticaHistorico:
    """Estatística descritiva sobre preços vencedores históricos da mesma unidade (spec 07 §8.4)."""

    n: int
    minimo: Decimal
    mediana: Decimal
    maximo: Decimal
    unidade: str
    diferenca_nosso_pct: Decimal | None = None


def estatistica_historico(
    amostra: Sequence[tuple[Decimal | None, str | None]],
    nosso_preco_unit: Decimal | None = None,
) -> EstatisticaHistorico | None:
    """Calcula n, mínimo, mediana (`percentile_disc(0.5)`) e máximo em Decimal sem interpolação.

    Devolve `None` se não houver valores válidos ou se houver unidades distintas (RF-07.13).
    """
    validos: list[tuple[Decimal, str]] = []
    for valor, unidade in amostra:
        if valor is None or valor < 0:
            continue
        un = (unidade or "").strip().upper() or "UN"
        validos.append((valor.quantize(Decimal("0.0001"), rounding=ROUND_HALF_UP), un))
    if not validos:
        return None
    unidades = {u for _, u in validos}
    if len(unidades) > 1:
        return None
    unidade_unica = next(iter(unidades))
    valores = sorted(v for v, _ in validos)
    n = len(valores)
    mediana = valores[(n - 1) // 2]
    dif: Decimal | None = None
    if nosso_preco_unit is not None and mediana > 0:
        dif = ((nosso_preco_unit - mediana) / mediana * CEM).quantize(
            Decimal("0.0001"), rounding=ROUND_HALF_UP
        )
    return EstatisticaHistorico(
        n=n,
        minimo=valores[0],
        mediana=mediana,
        maximo=valores[-1],
        unidade=unidade_unica,
        diferenca_nosso_pct=dif,
    )
