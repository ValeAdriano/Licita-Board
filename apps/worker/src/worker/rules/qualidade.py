"""Verificações de qualidade dos dados (Fase 13, §3.1). Código puro: sem I/O, banco nem relógio.

"agora"/"hoje" entram por parâmetro. Cada função recebe linhas já lidas e devolve `Achado`s.
`detalhe` leva só ids, contagens, datas e códigos: nunca texto livre nem PII.
`empresa_id` None = achado de plataforma. Limiares são parâmetros com o default da spec
(o de 24 meses das fichas aguarda a pergunta 7).
"""

import calendar
from collections import Counter, defaultdict
from collections.abc import Sequence
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from typing import Any


@dataclass(frozen=True)
class Achado:
    codigo: str
    gravidade: str  # baixa | media | alta
    empresa_id: str | None
    tabela: str
    registro_id: str
    detalhe: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class AmostraEdital:
    id: str
    publicado_em: datetime
    encontrado: bool


@dataclass(frozen=True)
class EditalRef:
    id: str
    fonte: str
    id_externo: str
    orgao: str
    numero: str
    objeto: str
    vinculado_a: str | None = None


@dataclass(frozen=True)
class Fonte:
    id: str
    nome: str
    ativa: bool
    ultima_checagem_ok: bool | None
    ultima_execucao: datetime | None
    intervalo: timedelta


@dataclass(frozen=True)
class Produto:
    id: str
    empresa_id: str
    categoria: str
    categorias_dos_itens: list[str]


@dataclass(frozen=True)
class Ficha:
    id: str
    empresa_id: str
    valida_ate: date | None
    situacao: str
    data_emissao: date | None


@dataclass(frozen=True)
class Pendencia:
    empresa_id: str
    edital_id: str
    ausentes: int
    vencidos: int


@dataclass(frozen=True)
class Alerta:
    id: str
    empresa_id: str
    devido_em: datetime
    enviado: bool


@dataclass(frozen=True)
class Prazo:
    id: str
    empresa_id: str
    gravado: date
    recalculado: date


@dataclass(frozen=True)
class ContagemJob:
    tipo: str
    falhas_24h: int


def editais_nao_encontrados(
    amostra: Sequence[AmostraEdital], agora: datetime, horas: int = 48
) -> list[Achado]:
    return [
        Achado(
            "edital_nao_encontrado", "alta", None, "ops.amostra_cobertura", a.id, {"horas": horas}
        )
        for a in amostra
        if not a.encontrado and agora - a.publicado_em > timedelta(hours=horas)
    ]


def editais_duplicados(editais: Sequence[EditalRef]) -> list[Achado]:
    por_externo: dict[tuple[str, str], list[EditalRef]] = defaultdict(list)
    por_conteudo: dict[tuple[str, str, str], list[EditalRef]] = defaultdict(list)
    for e in editais:
        por_externo[(e.fonte, "".join(e.id_externo.lower().split()))].append(e)
        o, n, ob = (" ".join(x.lower().split()) for x in (e.orgao, e.numero, e.objeto))
        por_conteudo[(o, n, ob)].append(e)
    grupos: list[list[EditalRef]] = [g for g in por_externo.values() if len(g) > 1]
    for g in por_conteudo.values():
        membros = {e.id for e in g}
        # entre fontes diferentes e sem vínculo entre si
        if len({e.fonte for e in g}) > 1 and not any(e.vinculado_a in membros for e in g):
            grupos.append(g)
    vistos: set[frozenset[str]] = set()
    achados = []
    for g in grupos:
        ids = sorted(e.id for e in g)
        if frozenset(ids) in vistos:
            continue
        vistos.add(frozenset(ids))
        achados.append(
            Achado("edital_duplicado", "media", None, "pub.editais", ids[0], {"ids": ids})
        )
    return achados


def fontes_com_erro(fontes: Sequence[Fonte], agora: datetime) -> list[Achado]:
    return [
        Achado(
            "fonte_com_erro",
            "alta",
            None,
            "ops.fontes",
            f.id,
            {"checagem_ok": f.ultima_checagem_ok},
        )
        for f in fontes
        if f.ativa
        and (
            f.ultima_checagem_ok is False
            or (f.ultima_execucao is not None and agora - f.ultima_execucao > 2 * f.intervalo)
        )
    ]


def produtos_classificacao_suspeita(produtos: Sequence[Produto], minimo: int = 3) -> list[Achado]:
    achados = []
    for p in produtos:
        if len(p.categorias_dos_itens) < minimo:
            continue
        [(comum, _)] = Counter(p.categorias_dos_itens).most_common(1)
        if comum != p.categoria:
            achados.append(
                Achado(
                    "produto_classificacao_suspeita",
                    "baixa",
                    p.empresa_id,
                    "priv.produtos",
                    p.id,
                    {
                        "categoria": p.categoria,
                        "categoria_comum": comum,
                        "itens": len(p.categorias_dos_itens),
                    },
                )
            )
    return achados


def _meses_atras(d: date, meses: int) -> date:
    m = d.year * 12 + d.month - 1 - meses
    ano, mes = divmod(m, 12)
    return date(ano, mes + 1, min(d.day, calendar.monthrange(ano, mes + 1)[1]))


def fichas_desatualizadas(fichas: Sequence[Ficha], hoje: date, meses_max: int = 24) -> list[Achado]:
    corte = _meses_atras(hoje, meses_max)
    achados = []
    for f in fichas:
        if f.valida_ate is not None and f.valida_ate < hoje:
            motivo = "vencida"
        elif f.situacao != "vigente":
            motivo = "situacao"
        elif f.data_emissao is not None and f.data_emissao < corte:
            motivo = "emissao_antiga"
        else:
            continue
        achados.append(
            Achado(
                "ficha_desatualizada",
                "media",
                f.empresa_id,
                "priv.fichas_tecnicas",
                f.id,
                {"motivo": motivo},
            )
        )
    return achados


def documentos_pendentes(pendencias: Sequence[Pendencia]) -> list[Achado]:
    return [
        Achado(
            "documento_pendente",
            "alta",
            p.empresa_id,
            "priv.documento_pendencias",
            p.edital_id,
            {"ausentes": p.ausentes, "vencidos": p.vencidos},
        )
        for p in pendencias
        if p.ausentes + p.vencidos > 0
    ]


def alertas_nao_enviados(
    alertas: Sequence[Alerta], agora: datetime, tolerancia: timedelta = timedelta(hours=2)
) -> list[Achado]:
    return [
        Achado("alerta_nao_enviado", "alta", a.empresa_id, "priv.agenda_alertas", a.id, {})
        for a in alertas
        if not a.enviado and agora - a.devido_em > tolerancia
    ]


def prazos_divergentes(prazos: Sequence[Prazo]) -> list[Achado]:
    return [
        Achado(
            "prazo_divergente",
            "alta",
            p.empresa_id,
            "priv.agenda_eventos",
            p.id,
            {"gravado": p.gravado.isoformat(), "recalculado": p.recalculado.isoformat()},
        )
        for p in prazos
        if p.gravado != p.recalculado
    ]


def jobs_falhando(contagens: Sequence[ContagemJob], minimo: int = 3) -> list[Achado]:
    return [
        Achado("job_falhando", "media", None, "ops.jobs", c.tipo, {"falhas_24h": c.falhas_24h})
        for c in contagens
        if c.falhas_24h >= minimo
    ]
