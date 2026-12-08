"""Classificação de atos posteriores à disputa publicados no PNCP (Fase 13, 13.5-b).

Código puro: sem I/O nem relógio.

Título de arquivo é dado (nunca instrução) e nunca vai para log.
Fornecedor PF é descartado (sem CPF/nome).
Os tipos devolvidos são os de priv.documentos_posteriores.tipo.
"""

import datetime as dt
import hashlib
import json
import re
import unicodedata
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse, urlunparse

_EXPLICITOS = {
    26: "homologacao",
    27: "ata_sessao",
    28: "ata_sessao",
    11: "ata_registro_precos",
    12: "contrato",
    17: "empenho",
}
_PEDIDO = "publicado no PNCP"
_MALFORMADO = (KeyError, ValueError, TypeError, AttributeError)


@dataclass(frozen=True)
class AtoPncp:
    tipo: str
    subtipo: str | None
    data_ato: dt.date
    numero: str | None
    link_publico: str | None
    observacao: str | None
    confianca: str  # 'certa' | 'provavel'
    id_externo: str
    hash_conteudo: str


@dataclass(frozen=True)
class Manual:
    tipo: str
    subtipo: str | None
    numero: str | None
    data_ato: dt.date


def _norm(s: str) -> str:
    return unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().upper().strip()


def _numero(s: str | None) -> str:
    return re.sub(r"[^A-Z0-9]", "", _norm(s or "")).lstrip("0")


def _data(s: str) -> dt.date:
    return dt.date.fromisoformat(s[:10])


def _link(u: Any) -> str | None:
    bruto = str(u or "")
    # recusa o que gera divergência entre parsers (barra invertida, userinfo, espaço, controle)
    proibido = any(c in "\\@" or c.isspace() or ord(c) < 32 for c in bruto)
    if not bruto or proibido:
        return None
    try:
        p = urlparse(bruto)
        host = p.hostname or ""
        porta = p.port
    except ValueError:
        return None
    if p.scheme != "https" or porta is not None or p.username or p.password:
        return None
    if host != "pncp.gov.br" and not host.endswith(".pncp.gov.br"):
        return None
    return urlunparse(("https", host, p.path, "", p.query, ""))


def _hash(*partes: Any) -> str:
    return hashlib.sha256(json.dumps(partes, default=str, ensure_ascii=False).encode()).hexdigest()


def _por_titulo(titulo: str) -> list[tuple[str, str | None, str | None]]:
    """(tipo, subtipo, observacao) provável a partir do título normalizado."""
    t = _norm(titulo)
    decisao = "DECISAO" in t or "RESPOSTA" in t or "JULGAMENTO" in t
    if "IMPUGNA" in t:
        return [("decisao", "impugnacao", None)] if decisao else [("outro", None, _PEDIDO)]
    if "RECURSO" in t or "CONTRARRAZ" in t:
        if "CONTRARRAZ" not in t and decisao:
            return [("decisao", "recurso", None)]
        return [("outro", None, _PEDIDO)]
    if "ESCLARECIMENTO" in t:
        if "RESPOSTA" in t or "DECISAO" in t:
            return [("decisao", "esclarecimento", None)]
        return [("outro", None, _PEDIDO)]
    achados: list[tuple[str, str | None, str | None]] = [
        (k, None, None)
        for k, p in (("homologacao", "HOMOLOGA"), ("adjudicacao", "ADJUDICA"))
        if p in t
    ]
    return achados or [("outro", None, None)]


def classificar_arquivo(doc: dict[str, Any], numero_controle_compra: str) -> list[AtoPncp]:
    """Atos de um arquivo; [] se não é ato ou se o registro é malformado.

    Um arquivo que gera mais de um ato (homologação e adjudicação): o primeiro mantém o id_externo
    `doc:{compra}:{seq}` e os seguintes ganham o sufixo `:{tipo}` (unique por acompanhamento).
    """
    try:
        return _classificar_arquivo(doc, numero_controle_compra)
    except _MALFORMADO:
        return []


def _classificar_arquivo(doc: dict[str, Any], numero_controle_compra: str) -> list[AtoPncp]:
    tid = doc.get("tipoDocumentoId")
    if tid in _EXPLICITOS:
        itens: list[tuple[str, str | None, str | None]] = [(_EXPLICITOS[tid], None, None)]
        confianca = "certa"
    elif tid in (16, 41):
        itens = _por_titulo(str(doc.get("titulo") or ""))
        confianca = "provavel"
    else:
        return []
    retirado = doc.get("statusAtivo") is False
    data = _data(str(doc["dataPublicacaoPncp"]))
    link = _link(doc.get("url") or doc.get("uri"))
    titulo = _norm(str(doc.get("titulo") or ""))
    out = []
    base = f"doc:{numero_controle_compra}:{doc['sequencialDocumento']}"
    for n, (tipo, sub, obs0) in enumerate(itens):
        obs = (f"{obs0}; " if obs0 else "") + "retirado no PNCP" if retirado else obs0
        out.append(
            AtoPncp(
                tipo, sub, data, None, link, obs, confianca,
                base if n == 0 else f"{base}:{tipo}",
                _hash(tipo, sub, data, link, titulo, retirado),
            )
        )  # fmt: skip
    return out


def ato_de_ata(ata: dict[str, Any]) -> AtoPncp | None:
    try:
        return _ato_de_ata(ata)
    except _MALFORMADO:
        return None


def _ato_de_ata(ata: dict[str, Any]) -> AtoPncp:
    numero = str(ata.get("numeroAtaRegistroPreco") or "") or None
    data = _data(str(ata.get("dataAssinatura") or ata["dataPublicacaoPncp"]))
    cancelada = bool(ata.get("cancelado"))
    return AtoPncp(
        "ata_registro_precos", None, data, numero, None,
        "cancelada no PNCP" if cancelada else None, "certa",
        f"ata:{ata['numeroControlePNCP']}",
        _hash("ata", data, numero, cancelada, ata.get("dataVigenciaFim")),
    )  # fmt: skip


def ato_de_contrato(c: dict[str, Any], cnpj_orgao_compra: str) -> AtoPncp | None:
    """None para adesão (outro órgão), fornecedor que não seja PJ e registro malformado."""
    try:
        return _ato_de_contrato(c, cnpj_orgao_compra)
    except _MALFORMADO:
        return None


def _ato_de_contrato(c: dict[str, Any], cnpj_orgao_compra: str) -> AtoPncp | None:
    if (c.get("orgaoEntidade") or {}).get("cnpj") != cnpj_orgao_compra or c.get(
        "tipoPessoa"
    ) != "PJ":
        return None
    tipo = (
        "empenho"
        if _norm(str((c.get("tipoContrato") or {}).get("nome") or "")) == "EMPENHO"
        else "contrato"
    )
    numero = str(c.get("numeroContratoEmpenho") or "") or None
    data = _data(str(c.get("dataAssinatura") or c["dataPublicacaoPncp"]))
    return AtoPncp(
        tipo, None, data, numero, None, None, "certa",
        f"contrato:{c['numeroControlePNCP']}",
        _hash(tipo, data, numero, c.get("dataVigenciaFim"), c.get("numeroRetificacao")),
    )  # fmt: skip


def casa_manual(ato: AtoPncp, m: Manual) -> bool:
    """Mesmo tipo/subtipo e (número normalizado igual ou data igual); sem tolerância de dias."""
    if (ato.tipo, ato.subtipo) != (m.tipo, m.subtipo):
        return False
    a, b = _numero(ato.numero), _numero(m.numero)
    if a and b:
        return a == b
    return ato.data_ato == m.data_ato
