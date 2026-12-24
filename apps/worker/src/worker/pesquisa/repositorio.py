"""Gravação do dado público de licitações (Fase 04): upsert por identificador oficial, versões de
retificação, itens individualizados e eventos de reavaliação. Uma transação por edital."""

import json
from dataclasses import dataclass, field
from typing import Any

import psycopg
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from worker.connectors.pncp import Compra, dumps

CAMPOS_EDITAL = (
    "numero_edital", "processo", "modalidade", "modo_disputa", "criterio_julgamento", "srp", "objeto",
    "valor_estimado", "situacao", "data_publicacao", "data_abertura_propostas",
    "data_encerramento_propostas", "data_sessao", "link_origem", "link_portal",
)  # fmt: skip


def _json(obj: Any) -> Jsonb:
    return Jsonb(obj, dumps=lambda o: json.dumps(o, default=str, ensure_ascii=False))


@dataclass
class Resultado:
    situacao: str  # novo | atualizado | igual
    edital_id: str
    versao: int
    arquivos_novos: list[str] = field(default_factory=list)


def ja_atualizado(conn: psycopg.Connection[Any], fonte_id: Any, compra: Compra) -> str | None:
    """Edital já conhecido cuja data de atualização na fonte não mudou: dispensa buscar itens e
    arquivos. Devolve o id (e marca a coleta) ou None."""
    if compra.atualizacao_global is None:
        return None
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select e.id from pub.editais e join pub.edital_versoes v "
            "on v.edital_id = e.id and v.versao = e.versao_atual "
            "where e.fonte_id = %s and e.id_externo = %s and v.conteudo ->> 'fonte_atualizacao' = %s",
            (fonte_id, compra.id_externo, str(compra.atualizacao_global)),
        )
        r = cur.fetchone()
        if r is None:
            return None
        cur.execute("update pub.editais set ultima_coleta_em = now() where id = %s", (r["id"],))
    conn.commit()
    return str(r["id"])


def _orgao(conn: psycopg.Connection[Any], c: Compra) -> Any:
    o = c.orgao
    with conn.cursor() as cur:
        cur.execute(
            "insert into pub.orgaos (cnpj, unidade_codigo, razao_social, esfera, uf, municipio, codigo_ibge) "
            "values (%s, %s, %s, %s, %s, %s, %s) on conflict (cnpj, unidade_codigo) do update set "
            "razao_social = excluded.razao_social, esfera = excluded.esfera, uf = excluded.uf, "
            "municipio = excluded.municipio, codigo_ibge = excluded.codigo_ibge returning id",
            (o.cnpj, o.unidade_codigo, o.razao_social, o.esfera, o.uf, o.municipio, o.codigo_ibge),
        )
        row = cur.fetchone()
    assert row is not None  # noqa: S101
    return row[0]


def _itens(conn: psycopg.Connection[Any], edital_id: Any, c: Compra, versao: int) -> None:
    for i in c.itens:
        conn.execute(
            "insert into pub.edital_itens (edital_id, tipo, numero_item, descricao, quantidade, "
            "unidade_medida, valor_unitario_estimado, valor_total_estimado, beneficio, situacao, "
            "versao_inicial) values (%s, 'item', %s, %s, %s, %s, %s, %s, %s, %s, %s) "
            "on conflict (edital_id, tipo, numero_item) do update set descricao = excluded.descricao, "
            "quantidade = excluded.quantidade, unidade_medida = excluded.unidade_medida, "
            "valor_unitario_estimado = excluded.valor_unitario_estimado, "
            "valor_total_estimado = excluded.valor_total_estimado, beneficio = excluded.beneficio, "
            "situacao = excluded.situacao, versao_final = null",
            (edital_id, i.numero_item, i.descricao, i.quantidade, i.unidade_medida,
             i.valor_unitario_estimado, i.valor_total_estimado, i.beneficio, i.situacao, versao),
        )  # fmt: skip
    # Item que sumiu na retificação fica registrado como retirado a partir desta versão.
    conn.execute(
        "update pub.edital_itens set versao_final = %s where edital_id = %s and tipo = 'item' "
        "and versao_final is null and numero_item <> all(%s)",
        (versao, edital_id, [i.numero_item for i in c.itens] or [-1]),
    )


def reconferir_pareceres(conn: psycopg.Connection[Any], edital_id: Any, marca: str) -> None:
    """O texto que vale mudou: reconfere os pareceres recursais que citam este edital, de qualquer empresa (inclusive depois da sessão)."""
    conn.execute(
        "select ops.enfileirar_pesquisa('validar_parecer', r.empresa_id, jsonb_build_object('parecer_id', r.id), 'parecer:' || r.id || ':texto:' || %s) "
        "from priv.pareceres_recursais r join priv.participacoes p on p.id = r.participacao_id join priv.acompanhamentos ac on ac.id = p.acompanhamento_id "
        "where ac.edital_id = %s and (exists (select 1 from priv.parecer_achados c where c.parecer_id = r.id and c.citacao_edital is not null) "
        "or exists (select 1 from priv.parecer_conferencias c where c.parecer_id = r.id and c.requisito_id is not null))",
        (marca, edital_id),
    )


def _arquivos(
    conn: psycopg.Connection[Any], edital_id: Any, c: Compra, versao: int
) -> tuple[list[str], bool]:
    """Ids dos arquivos a baixar e se o conjunto mudou (entrou, saiu, voltou ou trocou de título/tipo). Só mudar a ordem não conta.

    Título ou tipo novo na mesma URL é tratado como arquivo trocado: a linha antiga fica retirada (o texto dela deixa de valer) e outra é
    baixada. Se o conteúdo for o mesmo, `baixar` devolve a validade à antiga.
    """
    if not c.arquivos:  # pode ser falha da fonte: não retira nada
        return [], False
    listados = [list(x) for x in zip(*((a.url, a.titulo, a.tipo) for a in c.arquivos), strict=True)]
    # Os filhos de um ZIP saem junto com ele. Arquivo enviado à mão não tem URL e não entra aqui.
    mudou = (
        conn.execute(
            "with fora as (select r.id from pub.edital_arquivos r where r.edital_id = %s and r.url_origem is not null and r.arquivo_pai_id is null "
            "and r.retirado_na_versao is null and not exists (select 1 from unnest(%s::text[], %s::text[], %s::text[]) l (url, titulo, tipo) "
            "where l.url = r.url_origem and l.titulo is not distinct from r.titulo and l.tipo = r.tipo)) "
            "update pub.edital_arquivos f set retirado_na_versao = %s from fora where fora.id in (f.id, f.arquivo_pai_id) and f.retirado_na_versao is null",
            (edital_id, *listados, versao),
        ).rowcount
        > 0
    )
    if mudou:
        reconferir_pareceres(conn, edital_id, f"versao:{versao}")
    novos: list[str] = []
    for a in c.arquivos:
        # O conflito é com a linha desta URL que nunca foi baixada (sem hash): ela é reaproveitada.
        r = conn.execute(
            "insert into pub.edital_arquivos (edital_id, tipo, titulo, url_origem) select %s, %s, %s, %s where not exists "
            "(select 1 from pub.edital_arquivos where edital_id = %s and url_origem = %s and arquivo_pai_id is null and retirado_na_versao is null) "
            "on conflict (edital_id, url_origem, coalesce(sha256, '')) do update set tipo = excluded.tipo, titulo = excluded.titulo, "
            "status_arquivo = 'pendente', motivo = null, retirado_na_versao = null returning id",
            (edital_id, a.tipo, a.titulo, a.url, edital_id, a.url),
        ).fetchone()
        if r:
            novos.append(str(r[0]))
    return novos, mudou or bool(novos)


def gravar(conn: psycopg.Connection[Any], fonte_id: Any, c: Compra) -> Resultado:
    """Grava a compra completa (com itens e arquivos). Mesmo conteúdo não gera versão nova."""
    hash_novo = c.hash()
    orgao_id = _orgao(conn, c)
    conteudo = {**c.conteudo(), "fonte_atualizacao": str(c.atualizacao_global)}
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select e.id, e.versao_atual, e.hash_conteudo, v.conteudo as anterior from pub.editais e "
            "left join pub.edital_versoes v on v.edital_id = e.id and v.versao = e.versao_atual "
            "where e.fonte_id = %s and e.id_externo = %s for update of e",
            (fonte_id, c.id_externo),
        )
        atual = cur.fetchone()
    valores = [c.campos[k] for k in CAMPOS_EDITAL]
    if atual is None:
        cols = ", ".join(CAMPOS_EDITAL)
        marcas = ", ".join(["%s"] * len(CAMPOS_EDITAL))
        with conn.cursor() as cur:
            cur.execute(
                f"insert into pub.editais (fonte_id, id_externo, orgao_id, hash_conteudo, {cols}) "  # noqa: S608
                f"values (%s, %s, %s, %s, {marcas}) returning id",
                (fonte_id, c.id_externo, orgao_id, hash_novo, *valores),
            )
            row = cur.fetchone()
        assert row is not None  # noqa: S101
        edital_id, versao = row[0], 1
        conn.execute(
            "insert into pub.edital_versoes (edital_id, versao, hash_conteudo, campos_alterados, conteudo) "
            "values (%s, 1, %s, '{}', %s)",
            (edital_id, hash_novo, _json(conteudo)),
        )
        _itens(conn, edital_id, c, versao)
        novos, _ = _arquivos(conn, edital_id, c, versao)
        conn.execute(
            "insert into pub.edital_eventos (edital_id, tipo, versao) values (%s, 'novo', 1)",
            (edital_id,),
        )
        conn.commit()
        return Resultado("novo", str(edital_id), versao, novos)

    edital_id = atual["id"]
    if atual["hash_conteudo"] == hash_novo:
        conn.execute("update pub.editais set ultima_coleta_em = now() where id = %s", (edital_id,))
        conn.commit()
        return Resultado("igual", str(edital_id), atual["versao_atual"])

    versao = atual["versao_atual"] + 1
    antes = atual["anterior"] or {}
    antes_campos = antes.get("campos", {})
    alterados = [k for k in CAMPOS_EDITAL if dumps(c.campos[k]) != dumps(antes_campos.get(k))]
    if dumps(c.conteudo()["itens"]) != dumps(antes.get("itens")):
        alterados.append("itens")
    novos, arquivos_mudaram = _arquivos(conn, edital_id, c, versao)
    if arquivos_mudaram:
        alterados.append("arquivos")
    sets = ", ".join(f"{k} = %s" for k in CAMPOS_EDITAL)
    conn.execute(
        f"update pub.editais set orgao_id = %s, hash_conteudo = %s, versao_atual = %s, "  # noqa: S608
        f"ultima_coleta_em = now(), {sets} where id = %s",
        (orgao_id, hash_novo, versao, *valores, edital_id),
    )
    conn.execute(
        "insert into pub.edital_versoes (edital_id, versao, hash_conteudo, campos_alterados, conteudo) "
        "values (%s, %s, %s, %s, %s)",
        (edital_id, versao, hash_novo, alterados, _json(conteudo)),
    )
    _itens(conn, edital_id, c, versao)
    eventos = ["retificado"]
    if {"data_abertura_propostas", "data_encerramento_propostas", "data_sessao"} & set(alterados):
        eventos.append("data_alterada")
    if "situacao" in alterados:
        eventos.append("situacao_alterada")
    if novos:
        eventos.append("arquivo_novo")
    for e in eventos:
        conn.execute(
            "insert into pub.edital_eventos (edital_id, tipo, versao) values (%s, %s, %s)",
            (edital_id, e, versao),
        )
    conn.commit()
    return Resultado("atualizado", str(edital_id), versao, novos)
