"""Job `importar_edital` (Fase 04, RF-04.16): edital que a coleta não achou, importado pelo link do PNCP ou por upload.

O que vale é a linha de `priv.importacoes` (a URL já passou pela lista de hosts no banco); o payload só
traz o id. Por link, só o PNCP é reconhecido; o resultado é o mesmo da coleta (mesma chave oficial): importar
duas vezes, ou algo que a coleta já trouxe, não duplica. Por upload (spec 04 §13), o arquivo já liberado pela
Fase 03 vira edital da fonte `manual` com chave `manual:<sha256>`; órgão já conhecido nunca é alterado (T10).
"""

import hashlib
import json
import re
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.connectors.pncp import ConectorPNCP, Http
from worker.documentos import Armazenamento
from worker.pesquisa.coleta import enfileirar_etapas
from worker.pesquisa.repositorio import gravar

_PNCP = re.compile(r"^https://pncp\.gov\.br/app/editais/(\d{14})/(\d{4})/(\d{1,9})/?$")


def importar(
    conn: psycopg.Connection[Any],
    importacao_id: str,
    http: Http,
    s3: Armazenamento | None = None,
) -> str:
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select i.id, i.empresa_id, i.url, i.tipo, i.documento_id, i.dados, f.id as fonte_id "
            "from priv.importacoes i, ops.fontes f "
            "where i.id = %s and i.status = 'pendente' and f.slug = 'pncp'",
            (importacao_id,),
        )
        imp = cur.fetchone()
    if imp is None:
        return "ja_processada"
    conn.execute(
        "update priv.importacoes set status = 'processando' where id = %s", (importacao_id,)
    )
    conn.commit()
    if imp["tipo"] == "upload":
        return _upload(conn, imp, s3)
    m = _PNCP.match(imp["url"] or "")
    if m is None:
        return _falhar(
            conn, importacao_id, "endereço não reconhecido: use o link do edital no PNCP"
        )
    conector = ConectorPNCP(http)
    compra = conector.compra_por_endereco(m.group(1), int(m.group(2)), int(m.group(3)))
    if compra is None:
        return _falhar(conn, importacao_id, "edital não encontrado no PNCP")
    r = gravar(conn, imp["fonte_id"], conector.detalhar(compra))
    if r.situacao == "novo":
        conn.execute("update pub.editais set origem = 'manual' where id = %s", (r.edital_id,))
    if r.situacao != "igual":
        enfileirar_etapas(conn, r)
    conn.execute(
        "update priv.importacoes set status = 'ok', edital_id = %s, erro = null where id = %s",
        (r.edital_id, importacao_id),
    )
    conn.commit()
    return r.situacao


def _upload(conn: psycopg.Connection[Any], imp: dict[str, Any], s3: Armazenamento | None) -> str:
    iid, d = str(imp["id"]), imp["dados"]
    if s3 is None:
        return _falhar(conn, iid, "armazenamento de arquivos desligado")
    with conn.cursor(row_factory=dict_row) as cur:
        # o worker não confia no id da versão: tem de ser do documento e da empresa do pedido, e liberada
        cur.execute(
            "select arquivo_chave, sha256, tamanho, tipo_real from priv.documento_versoes "
            "where id = %s and documento_id = %s and empresa_id = %s and status_arquivo = 'liberado' and sha256 is not null",
            (d["versao_id"], imp["documento_id"], imp["empresa_id"]),
        )
        v = cur.fetchone()
        if v is None:
            return _falhar(conn, iid, "arquivo não liberado")
        cur.execute("select id from ops.fontes where slug = 'manual'")
        fonte = cur.fetchone()
        assert fonte is not None  # noqa: S101 - criada pela migration
        cur.execute(
            "select id from pub.editais where fonte_id = %s and id_externo = %s",
            (fonte["id"], f"manual:{v['sha256']}"),
        )
        existente = cur.fetchone()
        if existente is not None:
            edital_id, situacao = existente["id"], "igual"
        else:
            edital_id, situacao = _gravar_manual(conn, fonte["id"], d, v, s3), "novo"
    conn.execute(
        "update priv.importacoes set status = 'ok', edital_id = %s, erro = null where id = %s",
        (edital_id, iid),
    )
    conn.commit()
    return situacao


def _gravar_manual(
    conn: psycopg.Connection[Any],
    fonte_id: Any,
    d: dict[str, Any],
    v: dict[str, Any],
    s3: Armazenamento,
) -> Any:
    with conn.cursor() as cur:
        # órgão já conhecido (pela coleta ou outro envio) fica como está: dado digitado nunca sobrescreve
        cur.execute(
            "insert into pub.orgaos (cnpj, razao_social, uf, municipio) values (%s, %s, %s, %s) "
            "on conflict (cnpj, unidade_codigo) do nothing",
            (d["cnpj"], d["orgao"], d["uf"], d["municipio"]),
        )
        cur.execute(
            "select id from pub.orgaos where cnpj = %s and unidade_codigo = '0'", (d["cnpj"],)
        )
        orgao = cur.fetchone()
        assert orgao is not None  # noqa: S101
        conteudo = {
            k: d[k]
            for k in ("cnpj", "orgao", "uf", "municipio", "numero", "objeto", "abertura", "link")
        }
        conteudo["sha256"] = v["sha256"]
        hash_conteudo = hashlib.sha256(json.dumps(conteudo, sort_keys=True).encode()).hexdigest()
        # a agenda lê a abertura de data_encerramento_propostas (fim do envio = início da sessão)
        cur.execute(
            "insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, "
            "data_encerramento_propostas, data_sessao, link_origem, hash_conteudo, origem) "
            "values (%s, %s, %s, %s, %s, %s, %s, %s, %s, 'manual') returning id",
            (fonte_id, f"manual:{v['sha256']}", orgao[0], d["numero"], d["objeto"],
             d["abertura"], d["abertura"], d.get("link"), hash_conteudo),
        )  # fmt: skip
        row = cur.fetchone()
        assert row is not None  # noqa: S101
        edital_id = row[0]
        cur.execute(
            "insert into pub.edital_versoes (edital_id, versao, hash_conteudo, campos_alterados, conteudo) "
            "values (%s, 1, %s, '{}', %s::jsonb)",
            (edital_id, hash_conteudo, json.dumps(conteudo, ensure_ascii=False)),
        )
        cur.execute(
            "insert into pub.edital_eventos (edital_id, tipo, versao) values (%s, 'novo', 1)",
            (edital_id,),
        )
        chave = f"editais/{edital_id}/{v['sha256']}"
        s3.copiar(v["arquivo_chave"], chave)
        cur.execute(
            "insert into pub.edital_arquivos (edital_id, tipo, titulo, coletado_em, tamanho, sha256, tipo_real, "
            "arquivo_chave, status_arquivo) values (%s, 'edital', 'Edital (enviado manualmente)', now(), %s, %s, %s, %s, 'liberado') "
            "returning id",
            (edital_id, v["tamanho"], v["sha256"], v["tipo_real"], chave),
        )
        arq = cur.fetchone()
        assert arq is not None  # noqa: S101
    conn.execute(
        "select ops.enfileirar_pesquisa('extrair_texto', null, %s::jsonb, %s)",
        (json.dumps({"arquivo_id": str(arq[0])}), f"extrair:{arq[0]}:{v['sha256']}"),
    )
    conn.execute(
        "select ops.enfileirar_pesquisa('avaliar_relevancia', null, %s::jsonb, %s)",
        (json.dumps({"edital_id": str(edital_id), "versao": 1}), f"avaliar:{edital_id}:1"),
    )
    return edital_id


def _falhar(conn: psycopg.Connection[Any], importacao_id: str, motivo: str) -> str:
    conn.execute(
        "update priv.importacoes set status = 'falhou', erro = %s where id = %s",
        (motivo, importacao_id),
    )
    conn.commit()
    return "falhou"
