"""Reavaliação ao retificar o edital (Fase 05, RF-05.9, spec §4.8). Roda a cada hora junto dos alertas.

Para cada acompanhamento aberto cujo edital ganhou versão nova desde a última notificação:
- avisa o responsável e os gestores (uma vez por versão) dizendo O QUE mudou, em fatos (o diff completo está na tela);
- se mudou data de propostas/abertura, marca "abertura a reconfirmar" (só uma pessoa desmarca, confirmando a abertura) e
  enfileira o recálculo dos prazos (o worker recalcula só o que a regra produz; override humano não é tocado);
- se mudou objeto, arquivos ou a descrição do item, derruba a aprovação técnica, refaz a análise (código puro, sem chamar a IA)
  e marca a versão que pediu a nova conferência;
- se mudou objeto ou itens, acrescenta o aviso "avalie reabrir o prazo de publicação" (⚖️ decisão humana: o sistema só avisa).
O texto do aviso jurídico é provisório (pergunta 13 da spec) e a regra de disparo ainda não foi validada pelo jurídico.
"""

import json
import logging
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.agenda_alertas import destinatarios

log = logging.getLogger("worker.agenda_retificacao")

ROTULO = {
    "itens": "itens", "arquivos": "arquivos", "objeto": "objeto", "situacao": "situação", "valor_estimado": "valor estimado",
    "data_encerramento_propostas": "fim do prazo de propostas", "data_abertura_propostas": "início das propostas",
    "data_sessao": "data da sessão", "data_publicacao": "data de publicação", "modalidade": "modalidade",
    "modo_disputa": "modo de disputa", "criterio_julgamento": "critério de julgamento", "numero_edital": "número do edital",
    "processo": "processo", "srp": "registro de preços", "link_origem": "link de origem", "link_portal": "link do portal",
}  # fmt: skip
MUDA_DATA = frozenset({"data_encerramento_propostas", "data_abertura_propostas", "data_sessao"})
MUDA_PROPOSTA = frozenset({"objeto", "itens"})
MUDA_ANALISE = frozenset({"objeto", "itens", "arquivos"})


def _campos(conn: psycopg.Connection[Any], edital: Any, depois_de: int, ate: int) -> set[str]:
    with conn.cursor() as cur:
        cur.execute(
            "select distinct unnest(campos_alterados) from pub.edital_versoes where edital_id = %s and versao > %s and versao <= %s",
            (edital, depois_de, ate),
        )
        return {r[0] for r in cur.fetchall()}


def _itens_mudados(
    conn: psycopg.Connection[Any], edital: Any, de: int, ate: int
) -> set[int] | None:
    """Itens cuja descrição ou unidade mudou (ou que saíram) entre as duas versões; None = não dá para saber, vale para todos."""
    versoes = {}
    for versao, itens, total in conn.execute(
        "select versao, conteudo -> 'itens', (conteudo ->> 'itens_total')::int from pub.edital_versoes where edital_id = %s and versao in (%s, %s)",
        (edital, de, ate),
    ).fetchall():
        if not itens or total != len(itens):  # versão sem conteúdo ou com a lista cortada
            return None
        versoes[versao] = {
            i.get("numero_item"): (i.get("descricao"), i.get("unidade_medida")) for i in itens
        }
    if len(versoes) < 2:
        return None
    antes, depois = versoes[de], versoes[ate]
    return {n for n in antes if antes[n] != depois.get(n)}


def _reabrir_analises(
    conn: psycopg.Connection[Any], a: dict[str, Any], campos: set[str]
) -> tuple[int, set[Any]]:
    """Derruba a aprovação e refaz as análises atingidas. Devolve quantas estavam aprovadas e por quem."""
    if not campos & MUDA_ANALISE:
        return 0, set()
    so_itens = campos & MUDA_ANALISE == {"itens"}
    mudados = (
        _itens_mudados(conn, a["edital_id"], a["notificada"], a["versao_atual"])
        if so_itens
        else None
    )
    if mudados == set():  # só valor, quantidade ou item novo: nada do que foi conferido mudou
        return 0, set()
    atingidas = conn.execute(
        "select x.id, x.aprovado_por from priv.analises_item x join priv.participacoes p on p.id = x.participacao_id "
        "left join pub.edital_itens i on i.id = p.item_id where p.acompanhamento_id = %s and x.empresa_id = %s and p.deleted_at is null "
        "and (%s::int[] is null or i.numero_item is null or i.numero_item = any(%s::int[])) for update of x",
        (a["id"], a["empresa_id"], *([None if mudados is None else sorted(mudados)] * 2)),
    ).fetchall()
    for analise, _ in atingidas:
        conn.execute(
            "update priv.analises_item set aprovado_por = null, aprovado_em = null, aprovado_resumo = null, resumo = null, reaberta_versao = %s where id = %s",
            (a["versao_atual"], analise),
        )
        conn.execute(
            "select ops.enfileirar_pesquisa('analisar_item', %s, %s::jsonb, %s)",
            (
                a["empresa_id"],
                json.dumps({"analise_id": str(analise)}),
                f"analise:{analise}:versao:{a['versao_atual']}",
            ),
        )
    aprovadores = [quem for _, quem in atingidas if quem]
    return len(aprovadores), set(aprovadores)


def reavaliar(conn: psycopg.Connection[Any]) -> dict[str, int]:
    r = {"avisados": 0, "reconfirmar": 0}
    cache: dict[Any, dict[str, list[Any]]] = {}
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select a.id, a.empresa_id, a.responsavel_id, a.edital_id, a.retificacao_notificada_versao as notificada, "
            "e.versao_atual, e.numero_edital, g.razao_social as orgao from priv.acompanhamentos a "
            "join pub.editais e on e.id = a.edital_id join pub.orgaos g on g.id = e.orgao_id "
            "where a.deleted_at is null and a.status not in ('encerrado', 'desistiu') "
            "and e.versao_atual > a.retificacao_notificada_versao",
        )
        pendentes = cur.fetchall()
    for a in pendentes:
        campos = _campos(conn, a["edital_id"], a["notificada"], a["versao_atual"])
        if campos:  # versão sem campo alterado (só reprocessamento) não gera aviso
            mudou_data = bool(campos & MUDA_DATA)
            lista = ", ".join(sorted(ROTULO.get(c, c) for c in campos))
            corpo = (
                f"{a['orgao']}"
                + (f" · nº {a['numero_edital']}" if a["numero_edital"] else "")
                + f": mudou {lista}."
            )
            if mudou_data:
                corpo += " Reconfirme a data de abertura."
            if campos & MUDA_PROPOSTA:
                corpo += " A retificação altera o conteúdo da proposta: avalie a necessidade de reabrir o prazo de publicação (decisão sua)."
            analises, aprovadores = _reabrir_analises(conn, a, campos)
            if analises:
                corpo += f" {analises} análise(s) técnica(s) voltaram para conferência."
            if (
                campos & MUDA_ANALISE
            ):  # a proposta confere de novo quantidade e aprovação técnica; a final é imutável
                conn.execute(
                    "select ops.enfileirar_pesquisa('gerar_proposta', empresa_id, jsonb_build_object('proposta_id', id), 'proposta:' || id || ':edital:' || %s) "
                    "from priv.propostas where acompanhamento_id = %s and empresa_id = %s and status <> 'final' and deleted_at is null",
                    (str(a["versao_atual"]), a["id"], a["empresa_id"]),
                )
            ds = destinatarios(conn, cache, a["empresa_id"])
            for u in {
                *ds["gestores"],
                *([a["responsavel_id"]] if a["responsavel_id"] else []),
                *(aprovadores & set(ds["todos"])),
            }:
                conn.execute(
                    "insert into core.notificacoes (usuario_id, empresa_id, modulo, tipo, titulo, corpo, link) "
                    "values (%s, %s, 'agenda', 'agenda_retificacao', 'Edital retificado', %s, %s)",
                    (u, a["empresa_id"], corpo[:1000], f"/agenda/acompanhamentos/{a['id']}"),
                )
            r["avisados"] += 1
            if mudou_data:
                conn.execute(
                    "update priv.acompanhamentos set abertura_reconfirmar = true where id = %s",
                    (a["id"],),
                )
                conn.execute(
                    "select ops.enfileirar_pesquisa('calcular_prazos', %s, %s::jsonb, %s)",
                    (
                        a["empresa_id"],
                        json.dumps({"acompanhamento_id": str(a["id"])}),
                        f"retif:{a['id']}:{a['versao_atual']}",
                    ),
                )
                r["reconfirmar"] += 1
        conn.execute(
            "update priv.acompanhamentos set retificacao_notificada_versao = %s where id = %s",
            (a["versao_atual"], a["id"]),
        )
    conn.commit()
    log.info("retificações reavaliadas", extra={"ctx": r})
    return r
