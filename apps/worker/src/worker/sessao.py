"""Modo sessão (spec 09 §6): alerta imediato da intenção de recurso e lembrete antes da abertura.

O sistema não acessa o portal: reage ao que a pessoa registrou. O fim do prazo vem gravado no marco (`prazo_fim`); aqui só se avisa.
Idempotente por (evento, marco, usuário) em `priv.agenda_alertas`, como os demais alertas da agenda. O push é genérico
(gatilho do banco); quem não tem push ativo recebe e-mail, e quem tem recebe se o push falhar (`email_reserva`). Motivos do parecer só para quem tem `juridico/visualizar`.
"""

import logging
from datetime import datetime, timedelta
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.agenda_alertas import Resumo, _avisar
from worker.rules.alertas import FUSO

log = logging.getLogger("worker.sessao")

ANTECEDENCIA = timedelta(minutes=30)
RECOMENDACAO = {
    "recorrer": "Parecer: recorrer",
    "nao_recorrer": "Parecer: não recorrer",
    "apenas_registrar": "Parecer: apenas registrar",
}

_PESSOAS = (
    "select u.id, bool_or(p.modulo = 'juridico' and p.acao = 'elaborar_peca') as decide, bool_or(p.modulo = 'juridico' and p.acao = 'visualizar') as ve_motivos, "
    "bool_or(p.modulo = 'agenda' and p.acao = 'editar') as edita, "
    "exists (select 1 from core.dispositivos_push d where d.usuario_id = u.id and d.revogado_em is null) as tem_push "
    "from core.vinculos v join core.usuarios u on u.id = v.usuario_id and u.ativo and u.deleted_at is null "
    "join core.permissoes p on p.vinculo_id = v.id where v.empresa_id = %s and v.ativo and v.deleted_at is null and v.papel <> 'CLIENTE' "
    "group by u.id having bool_or(p.modulo = 'agenda' and p.acao = 'visualizar')"
)


def _linhas(conn: psycopg.Connection[Any], sql: str, *params: Any) -> list[dict[str, Any]]:
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(sql, params)
        return cur.fetchall()


def _motivos(conn: psycopg.Connection[Any], acompanhamento: Any, participacao: Any) -> str:
    """Só o que já está registrado: recomendação humana e quantos achados têm prova. Nada é gerado aqui."""
    r = _linhas(
        conn,
        "select pr.recomendacao, (select count(*) from priv.parecer_achados a where a.parecer_id = pr.id and a.classificacao in ('forte', 'moderada') "
        "and (a.prova is not null or a.concorrente_confere)) as provas from priv.pareceres_recursais pr "
        "join priv.participacoes pa on pa.id = pr.participacao_id where pa.acompanhamento_id = %s and pa.deleted_at is null "
        "and (%s::uuid is null or pa.id = %s::uuid)",
        acompanhamento, participacao, participacao,
    )  # fmt: skip
    if not r:
        return "Sem análise registrada."
    if len(r) > 1:
        return f"{len(r)} itens com análise registrada."
    recomendacao = RECOMENDACAO.get(r[0]["recomendacao"], "Parecer sem recomendação")
    return f"{recomendacao}, {r[0]['provas']} ponto(s) com prova."


def email_reserva(conn: psycopg.Connection[Any], notificacao_id: str) -> None:
    """O push de um aviso da sessão não chegou a nenhum aparelho: vai por e-mail, uma vez, sem esperar as novas tentativas."""
    conn.execute(
        "select ops.enfileirar_pesquisa('email_agenda', ev.empresa_id, jsonb_build_object('usuario_id', n.usuario_id, 'evento_id', ev.id, "
        "'marco', case n.tipo when 'sessao_intencao' then 'sessao' else 'abertura' end), 'agenda:reserva:' || n.id) "
        "from core.notificacoes n join priv.agenda_eventos ev on ev.empresa_id = n.empresa_id "
        "and n.link = '/agenda/acompanhamentos/' || ev.acompanhamento_id || '/sessao' "
        "and ev.tipo = case n.tipo when 'sessao_intencao' then 'intencao_recurso' else 'disputa' end "
        "where n.id = %s and n.tipo in ('sessao_intencao', 'sessao_abertura')",
        (notificacao_id,),
    )
    conn.commit()


def alertar(
    conn: psycopg.Connection[Any], payload: dict[str, Any], empresa: Any, push: bool = True
) -> int:
    """Avisa o jurídico, o responsável e quem registrou. Devolve quantas pessoas foram avisadas agora.

    `push`: o servidor envia push; sem isso, o e-mail vai para todos."""
    if payload.get("marco_id"):
        fatos = _linhas(
            conn,
            # corrigido antes de o aviso sair: avisa o que vale agora (a correção que não muda o fim não tem aviso próprio)
            "with recursive m as (select * from priv.sessao_marcos where id = %s and empresa_id = %s and deleted_at is null "
            "union all select s.* from priv.sessao_marcos s join m on s.substitui_id = m.id) "
            "select m.id, m.acompanhamento_id, m.participacao_id, m.prazo_fim, m.created_by as autor from m "
            "where not exists (select 1 from priv.sessao_marcos s where s.substitui_id = m.id) "
            "and not exists (select 1 from priv.sessao_marcos d where d.prazo_id = m.id)",
            payload["marco_id"], empresa,
        )  # fmt: skip
        chave = f"sessao:{fatos[0]['id']}" if fatos else ""
    else:
        fatos = _linhas(
            conn,
            "select pa.acompanhamento_id, r.participacao_id, null::timestamptz as prazo_fim, r.registrado_por as autor "
            "from priv.resultados_item r join priv.participacoes pa on pa.id = r.participacao_id where r.id = %s and r.empresa_id = %s and r.gatilho_recursal",
            payload["resultado_id"], empresa,
        )  # fmt: skip
        chave = f"sessao:{payload['resultado_id']}:{payload['sessao_id']}"
    if not fatos:  # já decidido, resultado que deixou de ser desfavorável, ou de outra empresa
        return 0
    fato = fatos[0]
    ev = _linhas(
        conn,
        "select ev.id, ev.empresa_id, ev.acompanhamento_id, ev.responsavel_id, a.responsavel_id as acomp_responsavel, g.razao_social as orgao "
        "from priv.agenda_eventos ev join priv.acompanhamentos a on a.id = ev.acompanhamento_id join pub.editais e on e.id = a.edital_id "
        "join pub.orgaos g on g.id = e.orgao_id where ev.acompanhamento_id = %s and ev.empresa_id = %s and ev.tipo = 'intencao_recurso' and a.deleted_at is null",
        fato["acompanhamento_id"], empresa,
    )  # fmt: skip
    if not ev:
        return 0
    e = ev[0]
    if payload.get("marco_id"):
        titulo = "Prazo de intenção de recurso aberto"
        fim = fato["prazo_fim"]
        prazo = (
            f"até {fim.astimezone(FUSO):%H:%M} (Brasília)" if fim else "imediato: manifeste agora"
        )
        corpo = f"{e['orgao']} · {prazo}."
    else:
        titulo = "Resultado desfavorável na sessão"
        corpo = f"{e['orgao']} · avalie a intenção de recurso agora."
    r = Resumo()
    ligados = {e["responsavel_id"], e["acomp_responsavel"], fato["autor"]}
    motivos = _motivos(conn, fato["acompanhamento_id"], fato["participacao_id"])
    for p in _linhas(conn, _PESSOAS, empresa):
        if p["decide"] or p["id"] in ligados:
            texto = f"{corpo} {motivos}" if p["ve_motivos"] else corpo
            _avisar(
                conn, e, p["id"], chave, titulo, texto, "sessao_intencao", r,
                sufixo="/sessao", email=None if push and p["tem_push"] else "sessao",
            )  # fmt: skip
    conn.commit()
    if r.alertas == 0:
        log.warning(
            "alerta da sessão sem destinatário novo", extra={"ctx": {"evento": str(e["id"])}}
        )
    return r.alertas


def lembrar_aberturas(conn: psycopg.Connection[Any], agora: datetime, push: bool = True) -> int:
    """30 minutos antes da abertura, avisa quem opera a sessão: responsáveis ou, se não há, quem edita a agenda. Uma vez por data."""
    r = Resumo()
    for e in _linhas(
        conn,
        "select ev.id, ev.empresa_id, ev.acompanhamento_id, a.data_abertura, a.abertura_confirmada, g.razao_social as orgao, "
        "array_remove(array[ev.responsavel_id, a.responsavel_id] || array(select responsavel_id from priv.participacoes pa "
        "where pa.acompanhamento_id = a.id and pa.deleted_at is null), null) as responsaveis "
        "from priv.acompanhamentos a join priv.agenda_eventos ev on ev.acompanhamento_id = a.id and ev.tipo = 'disputa' "
        "join pub.editais e on e.id = a.edital_id join pub.orgaos g on g.id = e.orgao_id "
        "where a.deleted_at is null and a.status not in ('encerrado', 'desistiu') and a.data_abertura > %s and a.data_abertura <= %s",
        agora, agora + ANTECEDENCIA,
    ):  # fmt: skip
        pessoas = _linhas(conn, _PESSOAS, e["empresa_id"])
        donos = [p for p in pessoas if p["id"] in e["responsaveis"]] or [
            p for p in pessoas if p["edita"]
        ]
        abre = e["data_abertura"]
        corpo = f"{e['orgao']} · abertura às {abre.astimezone(FUSO):%H:%M} (Brasília)."
        if not e["abertura_confirmada"]:
            corpo += " Data ainda não confirmada: confira no portal."
        for p in donos:
            _avisar(
                conn, e, p["id"], f"abertura:{int(abre.timestamp())}", "A sessão abre em instantes", corpo, "sessao_abertura", r,
                sufixo="/sessao", email=None if push and p["tem_push"] else "abertura",
            )  # fmt: skip
    conn.commit()
    return r.alertas
