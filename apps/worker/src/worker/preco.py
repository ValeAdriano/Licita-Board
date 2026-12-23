"""Job `calcular_preco` (Fase 07): lê os insumos de UMA precificação e grava o resultado calculado por `rules/precos.py`.

Quem calcula é SEMPRE código puro (Decimal); este módulo só lê, chama e grava. Idempotente. Entrada que não permite
calcular (ex.: percentuais que somam 100%) grava a mensagem em `erro_calculo` para a pessoa corrigir, e o resultado fica
vazio (a aprovação exige resultado sem erro). Custos e margens são sigilo comercial: nada disto vai para log.

Os cenários (spec 07 §9) saem do mesmo job: mesmo cálculo, outro preço. A precificação fica travada do início ao fim, então quem muda um
insumo espera e invalida o resultado DEPOIS desta gravação: nunca sobra um número calculado com insumo antigo.
"""

import logging
from decimal import Decimal
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.rules.precos import (
    Disputa,
    Entrada,
    ErroPreco,
    Linha,
    calcular,
    calcular_cenario,
    fora_de_ordem,
    hash_insumos,
)

log = logging.getLogger("worker.preco")


def calcular_precificacao(
    conn: psycopg.Connection[Any], precificacao_id: str, empresa_job: Any = None
) -> bool | None:
    """True se calculou, False se a entrada era inválida (erro gravado), None se não existe/não é da empresa do job."""
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select id, empresa_id, quantidade, valor_estimado_unit, margem_desejada_pct, margem_minima_pct, casas_unitario, arredondamento, "
            "preco_proposto_unit, limite_inexequivel_pct, me_epp, percentual_empate_pct, base_disputa "
            "from priv.precificacoes where id = %s and deleted_at is null for update",
            (precificacao_id,),
        )
        p = cur.fetchone()
        if p is None or (empresa_job is not None and str(p["empresa_id"]) != str(empresa_job)):
            conn.rollback()
            return None  # nunca confie no payload: a precificação tem de ser da empresa do job (T2)
        cur.execute(
            "select categoria, forma, valor, percentual from priv.preco_linhas where precificacao_id = %s and empresa_id = %s and deleted_at is null",
            (p["id"], p["empresa_id"]),
        )
        linhas = tuple(
            Linha(
                "custo" if r["categoria"] == "custo" else "percentual",
                r["forma"],
                r["valor"],
                r["percentual"],
            )
            for r in cur.fetchall()
        )
    entrada = Entrada(
        quantidade=Decimal(p["quantidade"]), linhas=linhas, margem_desejada_pct=Decimal(p["margem_desejada_pct"]),
        margem_minima_pct=Decimal(p["margem_minima_pct"]), casas=p["casas_unitario"], modo=p["arredondamento"],
        preco_proposto=p["preco_proposto_unit"], valor_estimado_unit=p["valor_estimado_unit"],
        limite_inexequivel_pct=p["limite_inexequivel_pct"],
    )  # fmt: skip
    hash_ = hash_insumos(entrada)
    fora = _cenarios(conn, p, entrada, hash_)
    conn.execute(
        "update priv.precificacoes set hash_insumos = %s, cenarios_fora_de_ordem = %s where id = %s",
        (hash_, fora, p["id"]),
    )
    try:
        r = calcular(entrada)
    except ErroPreco as e:
        conn.execute(
            "update priv.precificacoes set erro_calculo = %s, calculado_em = now(), custo_direto_unit = null, percentuais_sobre_preco = null, "
            "preco_minimo_unit = null, preco_oferta_unit = null, preco_final_unit = null, total_proposta = null, margem_bruta_pct = null, "
            "margem_liquida_pct = null, diferenca_estimado_pct = null, abaixo_do_minimo = null, risco_inexequivel = null where id = %s",
            (str(e), p["id"]),
        )
        conn.commit()
        log.info("precificação com entrada inválida", extra={"ctx": {"precificacao": str(p["id"])}})
        return False
    conn.execute(
        "update priv.precificacoes set erro_calculo = null, calculado_em = now(), custo_direto_unit = %s, percentuais_sobre_preco = %s, "
        "preco_minimo_unit = %s, preco_oferta_unit = %s, preco_final_unit = %s, total_proposta = %s, margem_bruta_pct = %s, margem_liquida_pct = %s, "
        "diferenca_estimado_pct = %s, abaixo_do_minimo = %s, risco_inexequivel = %s where id = %s",
        (
            r.custo_direto_unit, r.percentuais_sobre_preco, r.preco_minimo_unit, r.preco_oferta_unit, r.preco_final_unit, r.total_proposta,
            r.margem_bruta_pct, r.margem_liquida_pct, r.diferenca_estimado_pct, r.abaixo_do_minimo, r.risco_inexequivel, p["id"],
        ),
    )  # fmt: skip
    conn.commit()
    log.info("preço calculado", extra={"ctx": {"precificacao": str(p["id"])}})
    return True


def _cenarios(
    conn: psycopg.Connection[Any], p: dict[str, Any], entrada: Entrada, hash_: str
) -> bool:
    """Recalcula os cenários da precificação (já travada). Erro de um fica nele. Devolve se os preços estão fora da ordem esperada."""
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select id, tipo, preco_informado_unit, melhor_oferta, hash_insumos, aprovado_em from priv.cenarios_preco "
            "where precificacao_id = %s and empresa_id = %s and deleted_at is null for update",
            (p["id"], p["empresa_id"]),
        )
        cenarios = cur.fetchall()
    disputa = Disputa(p["base_disputa"], p["me_epp"], p["percentual_empate_pct"])
    # aprovado com outros custos: a aprovação cai (o banco já derruba ao mudar um insumo; aqui é a segunda trava)
    caiu = {c["id"] for c in cenarios if c["aprovado_em"] and c["hash_insumos"] != hash_}
    piso: Decimal | None = None
    precos: dict[str, Decimal] = {}
    for c in sorted(cenarios, key=lambda c: c["tipo"] != "minimo_autorizado"):  # o piso primeiro
        try:
            r = calcular_cenario(
                entrada, c["preco_informado_unit"], disputa, c["melhor_oferta"], piso
            )
        except ErroPreco as e:
            conn.execute(
                "update priv.cenarios_preco set erro_calculo = %s, calculado_em = now(), hash_insumos = %s, preco_unit = null, total = null, "
                "margem_bruta_pct = null, margem_liquida_pct = null, diferenca_estimado_pct = null, abaixo_do_minimo = null, abaixo_do_autorizado = null, "
                "risco_inexequivel = null, empate_ficto = null, empate_limite_unit = null, cobre_melhor_oferta = null where id = %s",
                (str(e)[:300], hash_, c["id"]),
            )
            continue
        precos[c["tipo"]] = r.preco_unit
        if c["tipo"] == "minimo_autorizado" and c["aprovado_em"] and c["id"] not in caiu:
            piso = r.preco_unit
        conn.execute(
            "update priv.cenarios_preco set erro_calculo = null, calculado_em = now(), hash_insumos = %s, preco_unit = %s, total = %s, margem_bruta_pct = %s, "
            "margem_liquida_pct = %s, diferenca_estimado_pct = %s, abaixo_do_minimo = %s, abaixo_do_autorizado = %s, risco_inexequivel = %s, "
            "empate_ficto = %s, empate_limite_unit = %s, cobre_melhor_oferta = %s where id = %s",
            (
                hash_, r.preco_unit, r.total, r.margem_bruta_pct, r.margem_liquida_pct, r.diferenca_estimado_pct, r.abaixo_do_minimo,
                r.abaixo_do_autorizado, r.risco_inexequivel, r.empate_ficto, r.empate_limite_unit, r.cobre_melhor_oferta, c["id"],
            ),
        )  # fmt: skip
    if caiu:
        conn.execute(
            "update priv.cenarios_preco set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null, aprovacao_derrubada = true where id = any(%s)",
            (list(caiu),),
        )
    return fora_de_ordem(precos)
