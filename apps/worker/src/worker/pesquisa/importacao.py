"""Job `importar_edital` (Fase 04, RF-04.16): edital que a coleta não achou, importado pelo link do PNCP ou por upload.

O que vale é a linha de `priv.importacoes` (a URL já passou pela lista de hosts no banco); o payload só
traz o id. Por link, só o PNCP é reconhecido; o resultado é o mesmo da coleta (mesma chave oficial): importar
duas vezes, ou algo que a coleta já trouxe, não duplica. Por upload (spec 04 §13), o arquivo já liberado pela
Fase 03 vira edital da fonte `manual` com chave `manual:<sha256>`; órgão já conhecido nunca é alterado (T10).
Só PDF, publicado reescrito por `limpeza_pdf` (sem o que revela quem enviou nem conteúdo ativo).
"""

import hashlib
import json
import logging
import re
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.connectors.pncp import ConectorPNCP, Http
from worker.documentos import Armazenamento
from worker.pesquisa.coleta import enfileirar_etapas
from worker.pesquisa.limpeza_pdf import PdfRecusado, limpar_em_processo
from worker.pesquisa.repositorio import gravar

log = logging.getLogger("worker.importacao")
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
            # 'processando' de novo: a tentativa anterior caiu no meio (o job voltou à fila) e retoma
            "where i.id = %s and i.status in ('pendente', 'processando') and f.slug = 'pncp'",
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
        # e o documento ainda existe e continua sendo um edital enviado (nunca publica documento privado)
        cur.execute(
            "select v.arquivo_chave, v.sha256, v.tamanho, v.tipo_real from priv.documento_versoes v "
            "join priv.documentos doc on doc.id = v.documento_id and doc.empresa_id = v.empresa_id and doc.deleted_at is null "
            "join pub.tipos_documento t on t.id = doc.tipo_id and t.slug = 'edital_manual' "
            "where v.id = %s and v.documento_id = %s and v.empresa_id = %s and v.status_arquivo = 'liberado' and v.sha256 is not null",
            (d["versao_id"], imp["documento_id"], imp["empresa_id"]),
        )
        v = cur.fetchone()
        if v is None:
            return _falhar(conn, iid, "arquivo não liberado")
        if v["tipo_real"] != "application/pdf":
            return _falhar(conn, iid, "o edital enviado tem de ser PDF")
        cur.execute("select id from ops.fontes where slug = 'manual'")
        fonte = cur.fetchone()
        assert fonte is not None  # noqa: S101 - criada pela migration
    conn.commit()  # nenhuma transação aberta durante a leitura e a limpeza (podem levar minutos)
    original = s3.ler(v["arquivo_chave"])  # falha do S3 sobe: o job volta à fila
    try:
        limpo = limpar_em_processo(original)
    except PdfRecusado:
        return _falhar(conn, iid, "não foi possível ler o PDF para retirar os metadados")
    chave = f"editais/{{}}/{hashlib.sha256(limpo).hexdigest()}"
    edital_id, situacao = _gravar_manual(conn, fonte["id"], d, v, limpo)
    if situacao == "novo":
        # a gravação vai por último: se ela (ou o commit) falhar, nada do edital fica e o arquivo some
        try:
            s3.gravar(chave.format(edital_id), limpo)
        except Exception:
            conn.rollback()
            raise
    conn.execute(
        "update priv.importacoes set status = 'ok', edital_id = %s, erro = null where id = %s",
        (edital_id, iid),
    )
    try:
        conn.commit()
    except Exception:
        if situacao == "novo":  # commit falhou: a cópia já feita ficaria órfã no bucket
            try:
                s3.apagar(chave.format(edital_id))
            except Exception:  # o arquivo órfão já está limpo; o erro que importa é o do commit
                log.exception(
                    "arquivo de edital órfão no bucket",
                    extra={"ctx": {"edital_id": str(edital_id)}},
                )
        raise
    return situacao


def chave_manual(sha_arquivo: str, d: dict[str, Any]) -> str:
    """Mesmo arquivo E mesmos dados que a agenda usa: outro envio com abertura diferente vira outro edital,
    para que uma empresa nunca herde a data digitada por outra (prazo errado é erro proibido)."""
    base = json.dumps([sha_arquivo, d["cnpj"], d["numero"], d["abertura"]], ensure_ascii=False)
    return "manual:" + hashlib.sha256(base.encode()).hexdigest()


def _gravar_manual(
    conn: psycopg.Connection[Any],
    fonte_id: Any,
    d: dict[str, Any],
    v: dict[str, Any],
    limpo: bytes,
) -> tuple[Any, str]:
    id_externo = chave_manual(v["sha256"], d)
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
        # a agenda lê a abertura de data_encerramento_propostas (fim do envio = início da sessão) e a pede
        # confirmada; data_sessao nunca é deduzida de dado digitado (T10)
        # pedidos iguais em paralelo: um grava, o outro aponta o mesmo edital
        cur.execute(
            "insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, "
            "data_encerramento_propostas, link_origem, hash_conteudo, origem) "
            "values (%s, %s, %s, %s, %s, %s, %s, %s, 'manual') "
            "on conflict (fonte_id, id_externo) do nothing returning id",
            (fonte_id, id_externo, orgao[0], d["numero"], d["objeto"],
             d["abertura"], d.get("link"), hash_conteudo),
        )  # fmt: skip
        row = cur.fetchone()
        if row is None:
            cur.execute(
                "select id from pub.editais where fonte_id = %s and id_externo = %s",
                (fonte_id, id_externo),
            )
            existente = cur.fetchone()
            assert existente is not None  # noqa: S101
            return existente[0], "igual"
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
        sha = hashlib.sha256(limpo).hexdigest()
        chave = f"editais/{edital_id}/{sha}"
        cur.execute(
            "insert into pub.edital_arquivos (edital_id, tipo, titulo, coletado_em, tamanho, sha256, tipo_real, "
            "arquivo_chave, status_arquivo) values (%s, 'edital', 'Edital (enviado manualmente)', now(), %s, %s, %s, %s, 'liberado') "
            "returning id",
            (edital_id, len(limpo), sha, v["tipo_real"], chave),
        )
        arq = cur.fetchone()
        assert arq is not None  # noqa: S101
    conn.execute(
        "select ops.enfileirar_pesquisa('extrair_texto', null, %s::jsonb, %s)",
        (json.dumps({"arquivo_id": str(arq[0])}), f"extrair:{arq[0]}:{sha}"),
    )
    conn.execute(
        "select ops.enfileirar_pesquisa('avaliar_relevancia', null, %s::jsonb, %s)",
        (json.dumps({"edital_id": str(edital_id), "versao": 1}), f"avaliar:{edital_id}:1"),
    )
    return edital_id, "novo"


def _falhar(conn: psycopg.Connection[Any], importacao_id: str, motivo: str) -> str:
    conn.execute(
        "update priv.importacoes set status = 'falhou', erro = %s where id = %s",
        (motivo, importacao_id),
    )
    conn.commit()
    return "falhou"
