"""Job `gerar_declaracao` (Fase 08 §8): documento de uma declaração APROVADA (.docx e PDF, com SHA-256), que passa a `final`.

O texto vem pronto e congelado do banco (`texto_final`, com local, data e assinatura): aqui não se preenche nem se muda nada. O sistema nunca envia ao portal (regra 17).
"""

import hashlib
import logging
from typing import Any

import psycopg
from psycopg.rows import dict_row

from worker.docx import montar, paragrafo
from worker.proposta import Gravador, _converter

log = logging.getLogger("worker.declaracao")


def _documento(d: dict[str, Any]) -> bytes:
    corpo = [paragrafo(d["titulo"], negrito=True, tamanho=14, centro=True), paragrafo("")]
    return montar(corpo + [paragrafo(linha) for linha in d["texto_final"].splitlines()])


def gerar_declaracao(
    conn: psycopg.Connection[Any], declaracao_id: str, s3: Gravador | None, empresa_job: Any
) -> str:
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select id, empresa_id, acompanhamento_id, titulo, texto_final, aprovado_em from priv.declaracoes "
            "where id = %s and empresa_id = %s and status = 'aprovada'",
            (declaracao_id, empresa_job),
        )
        d = cur.fetchone()
    conn.rollback()  # a conversão para PDF demora: não segura transação aberta
    if d is None:
        return "ignorada"
    if s3 is None:
        raise RuntimeError("armazenamento não configurado")
    arquivo = _documento(d)
    sha = hashlib.sha256(arquivo).hexdigest()
    # O hash na chave impede que um job atrasado, de um texto já devolvido, troque o arquivo da declaração aprovada depois.
    chave = f"declaracoes/{d['empresa_id']}/{d['acompanhamento_id']}/{d['id']}-{sha[:16]}.docx"
    s3.gravar(chave, arquivo)
    pdf = _converter(arquivo)
    chave_pdf = chave[: -len(".docx")] + ".pdf"
    if pdf is not None:
        s3.gravar(chave_pdf, pdf)
    gravada = conn.execute(
        "update priv.declaracoes set status = 'final', arquivo_chave = %s, arquivo_sha256 = %s, arquivo_pdf_chave = %s, arquivo_pdf_sha256 = %s, gerado_em = now() "
        "where id = %s and status = 'aprovada' and aprovado_em = %s",
        (
            chave,
            sha,
            chave_pdf if pdf else None,
            hashlib.sha256(pdf).hexdigest() if pdf else None,
            d["id"],
            d["aprovado_em"],
        ),
    ).rowcount
    conn.commit()
    if not gravada:
        return "ignorada"  # devolvida a rascunho enquanto o documento era montado
    log.info("declaração final gerada", extra={"ctx": {"declaracao": str(d["id"])}})
    return "final"
