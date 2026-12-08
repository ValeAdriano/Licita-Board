"""Monitoramento diário de atos pós-disputa do PNCP (Fase 13, 13.5-b2; spec docs/specs/fase-13.md §4.1).

Um job `monitorar_atos_pncp` por compra por dia (payload: edital_id): a compra acompanhada por várias empresas é consultada uma vez
e o ato é gravado por acompanhamento (empresa_id sempre vem do acompanhamento, no banco). Primeiro o `historico`; só com novidade
busca arquivos, atas e contratos. Só link, nada é baixado. Título de arquivo é dado: nunca em log.
"""

import datetime as dt
import json
import logging
from dataclasses import asdict
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.connectors.pncp import DETALHE
from worker.pesquisa.http import ErroPermanente
from worker.pesquisa.resultados import extrair_endereco_pncp
from worker.rules.atos_pncp import (
    AtoPncp,
    Manual,
    ato_de_ata,
    ato_de_contrato,
    casa_manual,
    classificar_arquivo,
)

log = logging.getLogger("worker.atos_pncp")

JANELA_ENCERRADOS_DIAS = 180
PAGINA = 50
MAX_PAGINAS = 40  # trava contra paginação sem fim
# Acompanhamento monitorável: não encerrado/desistido, ou encerrado há até 180 dias (updated_at é o melhor marco que há).
_MONITORAVEL = (
    "a.deleted_at is null and (a.status not in ('encerrado', 'desistiu') "
    "or (a.status = 'encerrado' and a.updated_at > %(agora)s - make_interval(days => %(dias)s)))"
)


def _paginas(http: Any, url: str, tolerar_4xx: bool = False) -> list[Any]:
    """Todas as páginas de uma lista do PNCP (lista simples ou envelope `data`)."""
    out: list[Any] = []
    for pagina in range(1, MAX_PAGINAS + 1):
        try:
            r = http.get_json(url, {"pagina": pagina, "tamanhoPagina": PAGINA})
        except ErroPermanente:
            if tolerar_4xx:  # compra sem ata/contrato costuma responder 4xx
                return out
            raise
        lote = (r.get("data") if isinstance(r, dict) else r) or []
        out += lote
        restantes = r.get("paginasRestantes") if isinstance(r, dict) else None
        if (restantes is not None and restantes <= 0) or (restantes is None and len(lote) < PAGINA):
            break
    return out


_ZERO = dt.datetime.min.replace(tzinfo=dt.UTC)


def _data_log(x: Any) -> dt.datetime | None:
    """Data do log do historico como instante comparável (a origem não traz fuso: lê como UTC, só para comparar)."""
    try:
        d = dt.datetime.fromisoformat(str(x["logManutencaoDataInclusao"]))
    except (KeyError, TypeError, ValueError):
        return None
    return d if d.tzinfo else d.replace(tzinfo=dt.UTC)


def _marcar(
    conn: psycopg.Connection[Any],
    edital: str,
    agora: dt.datetime,
    ultimo: dt.datetime | None,
    erro: str | None,
) -> None:
    conn.execute(
        "insert into ops.atos_pncp_checagens (edital_id, ultimo_log_em, checado_em, erro_tipo, falhas_consecutivas) "
        "values (%(e)s, %(u)s, %(a)s, %(x)s, %(f)s) on conflict (edital_id) do update set "
        "ultimo_log_em = coalesce(%(u)s, ops.atos_pncp_checagens.ultimo_log_em), checado_em = %(a)s, erro_tipo = %(x)s, "
        "falhas_consecutivas = case when %(x)s is null then 0 else ops.atos_pncp_checagens.falhas_consecutivas + 1 end",
        {"e": edital, "u": ultimo, "a": agora, "x": erro, "f": 0 if erro is None else 1},
    )


def _json(a: AtoPncp, link_compra: str) -> str:
    d = asdict(a)
    d["data_ato"] = a.data_ato.isoformat()
    d["link_publico"] = a.link_publico or link_compra  # ata e contrato não trazem link próprio
    return json.dumps(d)


def _gravar(
    conn: psycopg.Connection[Any],
    edital: str,
    atos: list[AtoPncp],
    link_compra: str,
    agora: dt.datetime,
) -> dict[str, int]:
    resumo: dict[str, int] = {}
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select a.id from priv.acompanhamentos a where a.edital_id = %(e)s and " + _MONITORAVEL,
            {"e": edital, "agora": agora, "dias": JANELA_ENCERRADOS_DIAS},
        )
        acomps = [str(r["id"]) for r in cur.fetchall()]
        for acomp in acomps:
            cur.execute(
                "select id, tipo, subtipo, numero, data_ato from priv.documentos_posteriores "
                "where acompanhamento_id = %s and origem = 'manual' and id_externo is null and deleted_at is null",
                (acomp,),
            )
            manuais = {
                str(r["id"]): Manual(r["tipo"], r["subtipo"], r["numero"], r["data_ato"])
                for r in cur.fetchall()
            }
            for ato in atos:
                manual = next((i for i, m in manuais.items() if casa_manual(ato, m)), None)
                try:
                    with conn.transaction():  # um ato inválido não derruba a compra
                        cur.execute(
                            "select priv.gravar_ato_pncp(%s, %s::jsonb, %s) as r",
                            (acomp, _json(ato, link_compra), manual),
                        )
                        r = str((cur.fetchone() or {}).get("r"))
                except (
                    psycopg.errors.DataError,
                    psycopg.errors.IntegrityError,
                    psycopg.errors.NoDataFound,
                    psycopg.errors.RaiseException,
                ):
                    r = "invalido"
                if r == "casado" and manual:
                    del manuais[manual]
                resumo[r] = resumo.get(r, 0) + 1
    return resumo


def monitorar_edital(
    conn: psycopg.Connection[Any], edital_id: str, http: Any, agora: dt.datetime | None = None
) -> dict[str, int]:
    """Uma compra. Falha registra o tipo do erro em ops.atos_pncp_checagens e relança (o job tenta de novo e o painel enxerga)."""
    agora = agora or dt.datetime.now(dt.UTC)
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select e.id_externo, e.link_origem, c.ultimo_log_em from pub.editais e join ops.fontes f on f.id = e.fonte_id and f.slug = 'pncp' "
            "left join ops.atos_pncp_checagens c on c.edital_id = e.id where e.id = %s",
            (edital_id,),
        )
        ed = cur.fetchone()
    conn.commit()
    endereco = extrair_endereco_pncp(str(ed["id_externo"]), ed.get("link_origem")) if ed else None
    if ed is None or endereco is None:
        return {}
    cnpj, ano, seq = endereco
    base = f"{DETALHE}/{cnpj}/compras/{ano}/{seq}"
    controle = f"{cnpj}-1-{seq:06d}/{ano}"
    link_compra = f"https://pncp.gov.br/app/editais/{cnpj}/{ano}/{seq}"
    try:
        logs = _paginas(http, f"{base}/historico")
        ultimo = max((d for x in logs if (d := _data_log(x))), default=None)
        if ed["ultimo_log_em"] is not None and (ultimo or _ZERO) <= ed["ultimo_log_em"]:
            _marcar(conn, edital_id, agora, None, None)
            conn.commit()
            return {"sem_novidade": 1}
        atos = [
            a
            for d in (http.get_json(f"{base}/arquivos") or [])
            for a in classificar_arquivo(d, controle)
        ]
        atos += [a for r in _paginas(http, f"{base}/atas", True) if (a := ato_de_ata(r))]
        contratos = _paginas(http, f"{DETALHE}/{cnpj}/contratos/contratacao/{ano}/{seq}", True)
        atos += [a for r in contratos if (a := ato_de_contrato(r, cnpj))]
        resumo = _gravar(conn, edital_id, atos, link_compra, agora)
        _marcar(conn, edital_id, agora, ultimo, None)
        conn.commit()
    except Exception as e:
        conn.rollback()
        _marcar(conn, edital_id, agora, None, type(e).__name__)
        conn.commit()
        raise
    log.info("atos do PNCP", extra={"ctx": {"atos": len(atos), **resumo}})
    return resumo


def enfileirar(conn: psycopg.Connection[Any], agora: dt.datetime, hoje: dt.date) -> int:
    """Um job por compra monitorável (a mesma compra de várias empresas entra uma vez). Chave do dia: idempotente."""
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select distinct e.id, e.id_externo, e.link_origem from priv.acompanhamentos a join pub.editais e on e.id = a.edital_id "
            "join ops.fontes f on f.id = e.fonte_id and f.slug = 'pncp' where " + _MONITORAVEL,
            {"agora": agora, "dias": JANELA_ENCERRADOS_DIAS},
        )
        editais = cur.fetchall()
    n = 0
    for e in editais:
        if extrair_endereco_pncp(str(e["id_externo"]), e.get("link_origem")) is not None:
            conn.execute("select ops.enfileirar_atos_pncp(%s, %s)", (e["id"], hoje))
            n += 1
    conn.commit()
    return n
