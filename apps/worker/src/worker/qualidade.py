"""Job diário `auditoria_qualidade` (Fase 13, §3): lê os dados, aplica `rules/qualidade.py` e grava rodada e achados.

Verificações de empresa leem só linhas da própria empresa (T1: o worker tem BYPASSRLS). O `detalhe` passa por
allowlist por código (nunca texto livre). Achado aberto igual não duplica (índice único parcial no banco);
o que deixou de ser acusado é resolvido sozinho (resolvido_por nulo). Não implementadas por falta de dado:
`produto_classificacao_suspeita` (`pub.edital_itens` não tem categoria para comparar com a do produto). `documento_pendente` conta o resultado já
gravado do checklist por edital (não recalcula); `alerta_nao_enviado` confere o marco atual de cada prazo aberto
contra `priv.agenda_alertas` (o registro de envio do job de alertas).
"""

import json
import logging
from datetime import UTC, date, datetime, time, timedelta
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.agenda import DE_FATO, DIAS_INTERNOS, DO_EDITAL, _nao_uteis, garantir_feriados
from worker.agenda_alertas import destinatarios
from worker.rules import qualidade as q
from worker.rules.alertas import ABERTOS, dias_restantes, marco_atingido, rotulo_marco
from worker.rules.prazos import FUSO, Regra, calcular

log = logging.getLogger("worker.qualidade")

VERSAO = "1"
ALLOWLIST: dict[str, frozenset[str]] = {
    "edital_nao_encontrado": frozenset({"horas"}),
    "edital_duplicado": frozenset({"ids"}),
    "fonte_com_erro": frozenset({"checagem_ok"}),
    "ficha_desatualizada": frozenset({"motivo"}),
    "documento_pendente": frozenset({"ausentes", "vencidos"}),
    "alerta_nao_enviado": frozenset({"marco"}),
    "prazo_divergente": frozenset({"gravado", "recalculado"}),
    "job_falhando": frozenset({"falhas_24h"}),
}
MAX_IDS = 20  # o detalhe tem teto de 2 KB no banco


def _linhas(conn: psycopg.Connection[Any], sql: str, *args: Any) -> list[dict[str, Any]]:
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(sql, args or None)
        return cur.fetchall()


def _cobertura(conn: psycopg.Connection[Any], agora: datetime) -> list[q.Achado]:
    # só amostra já apurada: antes da apuração do mês "não encontrado" ainda não significa nada
    linhas = _linhas(
        conn,
        "select a.id, a.data_publicacao, exists (select 1 from ops.cobertura_resultados r where r.amostra_id = a.id and r.encontrado) as enc "
        "from ops.amostra_cobertura a where a.data_publicacao is not null "
        "and exists (select 1 from ops.cobertura_resultados r where r.amostra_id = a.id)",
    )
    amostra = [
        q.AmostraEdital(
            str(r["id"]), datetime.combine(r["data_publicacao"], time(), FUSO), r["enc"]
        )
        for r in linhas
    ]
    return q.editais_nao_encontrados(amostra, agora)


def _duplicados(conn: psycopg.Connection[Any]) -> list[q.Achado]:
    linhas = _linhas(
        conn,
        "select e.id, e.fonte_id, e.id_externo, o.razao_social as orgao, coalesce(e.numero_edital, '') as numero, left(e.objeto, 300) as objeto "
        "from pub.editais e join pub.orgaos o on o.id = e.orgao_id where e.ultima_coleta_em > now() - interval '30 days'",
    )
    editais = [
        q.EditalRef(
            str(r["id"]), str(r["fonte_id"]), r["id_externo"], r["orgao"], r["numero"], r["objeto"]
        )
        for r in linhas
    ]
    return q.editais_duplicados(editais)


def _fontes(conn: psycopg.Connection[Any], agora: datetime) -> list[q.Achado]:
    linhas = _linhas(
        conn,
        "select f.id, f.slug, f.ativa, f.ultima_pesquisa_em, cardinality(f.horarios) as n, f.created_at, "
        "(select c.ok from ops.fonte_checagens c where c.fonte_id = f.id order by c.em desc limit 1) as ok from ops.fontes f",
    )
    fontes = [
        q.Fonte(str(r["id"]), r["slug"], r["ativa"], r["ok"], r["ultima_pesquisa_em"],
                timedelta(hours=24 / max(r["n"], 1)), r["created_at"])
        for r in linhas
    ]  # fmt: skip
    return q.fontes_com_erro(fontes, agora)


def _fichas(conn: psycopg.Connection[Any], hoje: date) -> list[q.Achado]:
    # só a versão mais recente de cada produto (as anteriores ficam "substituidas" de propósito)
    linhas = _linhas(
        conn,
        "select distinct on (f.produto_id) f.id, f.empresa_id, f.valida_ate, f.situacao, f.data_emissao "
        "from priv.fichas_tecnicas f join priv.produtos p on p.id = f.produto_id and p.empresa_id = f.empresa_id and p.deleted_at is null "
        "order by f.produto_id, f.versao_ficha desc",
    )
    fichas = [
        q.Ficha(
            str(r["id"]), str(r["empresa_id"]), r["valida_ate"], r["situacao"], r["data_emissao"]
        )
        for r in linhas
    ]
    return q.fichas_desatualizadas(fichas, hoje)


def _documentos(conn: psycopg.Connection[Any]) -> list[q.Achado]:
    # "vence antes da sessão" conta como vencido: no dia da disputa o documento já não vale
    linhas = _linhas(
        conn,
        "select ex.empresa_id, ex.acompanhamento_id, "
        "count(*) filter (where r.situacao = 'ausente')::int as ausentes, "
        "count(*) filter (where r.situacao in ('vencido', 'vence_antes_da_sessao'))::int as vencidos "
        "from priv.checklist_exigencias ex "
        "join priv.checklist_resultados r on r.exigencia_id = ex.id and r.empresa_id = ex.empresa_id "
        "join priv.acompanhamentos ac on ac.id = ex.acompanhamento_id and ac.empresa_id = ex.empresa_id "
        "where ex.deleted_at is null and ex.aplicavel and ac.deleted_at is null and ac.status not in ('encerrado', 'desistiu') "
        "group by ex.empresa_id, ex.acompanhamento_id",
    )
    return q.documentos_pendentes(
        [
            q.Pendencia(
                str(r["empresa_id"]), str(r["acompanhamento_id"]), r["ausentes"], r["vencidos"]
            )
            for r in linhas
        ]
    )


def _alertas(conn: psycopg.Connection[Any], agora: datetime) -> list[q.Achado]:
    """Mesmo recorte do job de alertas (agenda_alertas.processar): marco atual de cada prazo aberto, enviado a alguém?

    Prazo sem destinatário (ninguém com agenda/visualizar e sem responsável) fica de fora: o job não tem a quem avisar.
    Qualquer edição do evento (updated_at) recomeça a conta das 2 h.
    """
    linhas = _linhas(
        conn,
        "select ev.id, ev.empresa_id, ev.data_limite_legal, ev.updated_at, ev.responsavel_id, a.responsavel_id as acomp_responsavel, "
        "array(select al.marco from priv.agenda_alertas al where al.evento_id = ev.id and al.empresa_id = ev.empresa_id) as marcos "
        "from priv.agenda_eventos ev join priv.acompanhamentos a on a.id = ev.acompanhamento_id and a.empresa_id = ev.empresa_id "
        "and a.deleted_at is null and a.status not in ('encerrado', 'desistiu') "
        "join pub.editais e on e.id = a.edital_id join pub.orgaos g on g.id = e.orgao_id "
        "where ev.status = any(%s) and ev.data_limite_legal is not null",
        list(ABERTOS),
    )
    cache: dict[Any, dict[str, list[Any]]] = {}
    alertas = []
    for r in linhas:
        if not (
            destinatarios(conn, cache, r["empresa_id"])["todos"]
            or r["responsavel_id"]
            or r["acomp_responsavel"]
        ):
            continue
        dias = dias_restantes(r["data_limite_legal"], agora)
        marco = marco_atingido(dias)
        if marco is None:
            continue
        # o marco vale desde a meia-noite (Brasília) do dia em que foi atingido; evento alterado depois recomeça a conta
        inicio = datetime.combine(
            agora.astimezone(FUSO).date() - timedelta(days=marco - dias), time(), FUSO
        )
        rotulo = rotulo_marco(marco)
        alertas.append(
            q.Alerta(
                str(r["id"]),
                str(r["empresa_id"]),
                max(inicio, r["updated_at"]),
                rotulo in r["marcos"],
                rotulo,
            )
        )
    return q.alertas_nao_enviados(alertas, agora)


def _prazos(conn: psycopg.Connection[Any], agora: datetime) -> list[q.Achado]:
    """Recalcula cada prazo calculado por regra, pela MESMA regra gravada e os feriados de hoje, e compara a data."""
    linhas = _linhas(
        conn,
        "select ev.id, ev.empresa_id, ev.tipo, ev.base_data, ev.data_limite_legal, ac.data_abertura, ac.prazo_esclarecimento_edital, "
        "ac.prazo_impugnacao_edital, ac.clausula_prazos, o.uf, o.codigo_ibge, "
        "r.evento, r.base, r.quantidade, r.unidade, r.sentido, r.limite_superior, r.artigo, r.prorrogavel, r.validada_por is not null as validada "
        "from priv.agenda_eventos ev "
        "join priv.acompanhamentos ac on ac.id = ev.acompanhamento_id and ac.empresa_id = ev.empresa_id "
        "join pub.editais e on e.id = ac.edital_id join pub.orgaos o on o.id = e.orgao_id "
        "join pub.regras_prazo r on r.id = ev.regra_id "
        "where ev.origem_prazo = 'regra' and ev.tipo = any(%s) and ev.base_data is not null and ev.data_limite_legal > %s "
        "and ev.status not in ('protocolado', 'respondido', 'dispensado', 'prazo_perdido') "
        "and ac.deleted_at is null and ac.status not in ('encerrado', 'desistiu')",
        [*DO_EDITAL, *DE_FATO],
        agora - timedelta(days=1),
    )
    if linhas:  # como o cálculo da agenda: feriados móveis dos anos em jogo já gravados
        anos = [r["base_data"].year for r in linhas]
        garantir_feriados(conn, range(min(anos) - 1, max(anos) + 3))
    cache: dict[tuple[Any, ...], Any] = {}
    prazos = []
    for r in linhas:
        base = r["base_data"]
        chave = (r["empresa_id"], r["uf"], r["codigo_ibge"], base.year)
        if chave not in cache:  # feriados da própria empresa (e os oficiais): nunca de outra
            cache[chave] = _nao_uteis(
                conn,
                r["empresa_id"],
                r["uf"],
                r["codigo_ibge"],
                date(base.year - 1, 1, 1),
                date(base.year + 2, 12, 31),
            )[0]
        regra = Regra(r["evento"], r["base"], r["quantidade"], r["unidade"], r["sentido"], r["artigo"],
                      r["limite_superior"], r["prorrogavel"], r["validada"])  # fmt: skip
        edital = (
            r["prazo_esclarecimento_edital"]
            if r["tipo"] == "esclarecimento"
            else r["prazo_impugnacao_edital"]
        )
        no_edital = r["tipo"] in DO_EDITAL
        res = calcular(regra, base, cache[chave], r["data_abertura"], edital if no_edital else None,
                       r["clausula_prazos"] if no_edital else None, DIAS_INTERNOS)  # fmt: skip
        prazos.append(
            q.Prazo(
                str(r["id"]),
                str(r["empresa_id"]),
                r["data_limite_legal"].astimezone(FUSO).date(),
                res.limite.astimezone(FUSO).date(),
            )
        )
    return q.prazos_divergentes(prazos)


def _jobs(conn: psycopg.Connection[Any], agora: datetime) -> list[q.Achado]:
    linhas = _linhas(
        conn,
        "select tipo, count(*)::int as n from ops.jobs where status = 'falhou' and updated_at > %s group by tipo",
        agora - timedelta(hours=24),
    )
    return q.jobs_falhando([q.ContagemJob(r["tipo"], r["n"]) for r in linhas])


def _gravar(conn: psycopg.Connection[Any], rodada: Any, a: q.Achado) -> None:
    detalhe = {k: v for k, v in a.detalhe.items() if k in ALLOWLIST.get(a.codigo, frozenset())}
    if isinstance(detalhe.get("ids"), list):
        detalhe["ids"] = detalhe["ids"][:MAX_IDS]
    conn.execute(
        "insert into ops.qualidade_achados (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id, detalhe) "
        "values (%s, %s, %s, %s, %s, %s, %s::jsonb) "
        "on conflict (codigo, empresa_id, tabela, registro_id) where resolvido_em is null "
        "do update set rodada_id = excluded.rodada_id, gravidade = excluded.gravidade, detalhe = excluded.detalhe",
        (rodada, a.codigo, a.gravidade, a.empresa_id, a.tabela, a.registro_id, json.dumps(detalhe)),
    )


def auditar(conn: psycopg.Connection[Any], agora: datetime | None = None) -> int:
    """Uma rodada completa. Devolve quantos achados abertos ela confirmou ou criou."""
    agora = agora or datetime.now(UTC)
    row = conn.execute(
        "insert into ops.qualidade_rodadas (versao_regras) values (%s) returning id", (VERSAO,)
    ).fetchone()
    assert row is not None  # noqa: S101
    rodada = row[0]
    conn.commit()
    try:
        achados = [
            *_cobertura(conn, agora), *_duplicados(conn), *_fontes(conn, agora),
            *_fichas(conn, agora.astimezone(FUSO).date()), *_documentos(conn), *_alertas(conn, agora),
            *_prazos(conn, agora),
            *_jobs(conn, agora),
        ]  # fmt: skip
        for a in achados:
            _gravar(conn, rodada, a)
        # o que não foi acusado nesta rodada deixou de valer: resolve sozinho (sem resolvido_por)
        conn.execute(
            "update ops.qualidade_achados set resolvido_em = now() where resolvido_em is null and codigo = any(%s) and rodada_id <> %s",
            (list(ALLOWLIST), rodada),
        )
        conn.execute(
            "update ops.qualidade_rodadas set concluida_em = now(), achados = %s where id = %s",
            (len(achados), rodada),
        )
        conn.execute("select ops.expurgar_achados_qualidade(180)")
        conn.commit()
    except Exception as e:
        conn.rollback()
        # só o tipo da exceção, nunca a mensagem (pode carregar dado)
        try:  # falha ao registrar o erro não esconde a exceção original
            conn.execute(
                "update ops.qualidade_rodadas set concluida_em = now(), erro = %s where id = %s",
                (type(e).__name__, rodada),
            )
            conn.commit()
        except Exception:
            conn.rollback()
        raise
    log.info("auditoria de qualidade", extra={"ctx": {"achados": len(achados)}})
    return len(achados)


def enfileirar(conn: psycopg.Connection[Any], hoje: date) -> None:
    conn.execute("select ops.enfileirar_qualidade(%s)", (hoje,))
    conn.commit()
