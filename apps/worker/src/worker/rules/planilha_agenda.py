"""Importação da planilha da agenda (Fase 05, RF-05.13): mapear colunas, ler cada linha e casar com edital conhecido.

Código puro: sem I/O, sem banco, sem IA, sem relógio implícito. Na dúvida a linha fica INCONSISTENTE com o motivo,
nunca é descartada em silêncio nem adivinhada. A linha só casa com edital que o sistema já tem: criar edital a
partir da planilha mostraria a agenda da empresa às outras (`pub` é visível a todas).
"""

import re
import unicodedata
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date, datetime
from decimal import Decimal, InvalidOperation
from enum import StrEnum

from worker.rules.alertas import FUSO


class Resultado(StrEnum):
    NOVA = "nova"
    DUPLICADA = "duplicada"
    INCONSISTENTE = "inconsistente"


# campo -> palavras do cabeçalho que o sugerem, da mais específica para a mais genérica
CAMPOS: dict[str, tuple[str, ...]] = {
    "link_pncp": ("link pncp", "pncp", "link do edital", "link edital"),
    "link_disputa": ("link da disputa", "link disputa", "link do portal", "link portal"),
    "cnpj_empresa": ("cnpj da empresa", "cnpj empresa", "cnpj licitante"),
    "cnpj_orgao": ("cnpj do orgao", "cnpj orgao", "cnpj"),
    "numero_edital": ("numero do edital", "n edital", "no edital", "edital", "pregao", "licitacao"),
    "processo": ("processo",),
    "modalidade": ("modalidade",),
    "item": ("numero do item", "n item", "item", "lote"),
    "orgao": ("orgao", "prefeitura", "comprador", "cliente", "entidade"),
    "abertura": ("data de abertura", "abertura", "data da disputa", "disputa", "data da sessao", "sessao", "data"),
    "portal": ("portal", "plataforma"),
    "marca": ("marca",),
    "modelo": ("modelo",),
    "valor_unitario": ("valor unitario", "preco unitario", "unitario"),
    "observacoes": ("observacoes", "observacao", "obs"),
}  # fmt: skip
LIMITES = {"portal": 120, "marca": 120, "modelo": 120, "observacoes": 4000, "processo": 80}

_PNCP = re.compile(r"^https://pncp\.gov\.br/app/editais/(\d{14})/(\d{4})/(\d{1,9})/?$")
_NUMERO_ANO = re.compile(r"(?<![\d.])(\d+)\s*[/-]\s*(\d{4})(?!\d)")
_MILHAR = re.compile(r"(?<![\d.])\d{1,3}(?:\.\d{3})+(?![\d.])")  # "90.012/2026" é o edital 90012
_ISO = re.compile(r"^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::\d{2})?)?$")
_BR = re.compile(
    r"^(\d{1,2})/(\d{1,2})/(\d{4}|\d{2})(?:\s*(?:(?:-|às|as|,)\s*)?(\d{1,2})[:hH](\d{2})?(?::\d{2})?\s*h?)?$"
)
MAX_DATA = 40
MAX_NUMERO = 100  # texto maior não é número de edital, e a busca ficaria lenta
# 'Concorrência 12/2026' não é o 'Pregão 12/2026' do mesmo órgão. Sigla ambígua (CC, CP) fica de fora: a linha entra com aviso.
MODALIDADES: dict[str, tuple[str, ...]] = {
    "pregao": ("pregao", "pe", "pp"),
    "concorrencia": ("concorrencia",),
    "dispensa": ("dispensa", "dl"),
    "inexigibilidade": ("inexigibilidade", "il"),
    "credenciamento": ("credenciamento",),
    "leilao": ("leilao",),
    "concurso": ("concurso",),
    "dialogo": ("dialogo",),
    "tomada": ("tomada", "tp"),
    "convite": ("convite",),
}
_DINHEIRO = re.compile(r"^[1-9]\d{0,2}(?:\.\d{3})+(?:,\d{1,4})?$|^\d+(?:,\d{1,4})?$|^\d+\.\d{1,2}$")


def normalizar(texto: str) -> str:
    """Minúsculas, sem acento e só com letras e números separados por um espaço."""
    sem = unicodedata.normalize("NFKD", texto).encode("ascii", "ignore").decode()
    return re.sub(r"[^a-z0-9]+", " ", sem.lower()).strip()


def sugerir_mapeamento(cabecalhos: Sequence[str]) -> dict[str, int]:
    """Campo -> índice da coluna. Cada coluna serve a um campo só; a pessoa confirma ou troca."""
    livres = {i: normalizar(c) for i, c in enumerate(cabecalhos) if normalizar(c)}
    mapa: dict[str, int] = {}
    # duas passadas: o nome igual ganha do nome que só contém a palavra
    for exato in (True, False):
        for campo, palavras in CAMPOS.items():
            if campo in mapa:
                continue
            for p in palavras:
                achada = next(
                    (i for i, c in livres.items() if (c == p if exato else f" {p} " in f" {c} ")),
                    None,
                )
                if achada is not None:
                    mapa[campo] = achada
                    del livres[achada]
                    break
    return mapa


@dataclass
class Linha:
    """Uma linha lida segundo o mapeamento. `erros` impedem importar; `avisos` só informam."""

    link_pncp: tuple[str, int, int] | None = None  # (CNPJ, ano, sequencial)
    link_disputa: str | None = None
    cnpj_empresa: str | None = None
    cnpj_orgao: str | None = None
    numero: tuple[str, int | None] | None = None
    modalidade: str | None = (
        None  # uma de MODALIDADES, da coluna própria ou escrita junto do número
    )
    processo: str | None = None
    item: int | None = None
    orgao: str | None = None
    abertura: datetime | None = None
    abertura_dia: date | None = None
    portal: str | None = None
    marca: str | None = None
    modelo: str | None = None
    valor_unitario: Decimal | None = None
    observacoes: str | None = None
    erros: list[str] = field(default_factory=list)
    avisos: list[str] = field(default_factory=list)


def chave_numero(texto: str) -> tuple[str, int | None] | None:
    """'Pregão Eletrônico nº 012/2026' -> ('12', 2026). Sem ano: ('12', None). Sem número ou com dois diferentes: None."""
    if len(texto) > MAX_NUMERO:
        return None
    texto = _MILHAR.sub(lambda m: m[0].replace(".", ""), texto)
    pares = {(n.lstrip("0") or "0", int(a)) for n, a in _NUMERO_ANO.findall(texto)}
    if pares:
        return pares.pop() if len(pares) == 1 else None
    numeros = re.findall(r"\d+", texto)
    return (numeros[0].lstrip("0") or "0", None) if len(numeros) == 1 else None


def ler_data(texto: str) -> tuple[date, datetime | None] | None:
    """(dia, instante em Brasília). Sem hora escrita, o instante é None: 00:00 seria um horário inventado."""
    t = texto.strip()
    if len(t) > MAX_DATA:
        return None
    if m := _ISO.match(t):
        a, me, d, h, mi = m.groups()
    elif m := _BR.match(t):
        d, me, a, h, mi = m.groups()
        a = f"20{a}" if len(a) == 2 else a
    else:
        return None
    try:
        dia = date(int(a), int(me), int(d))
        if h is None:
            return dia, None
        return dia, datetime(dia.year, dia.month, dia.day, int(h), int(mi or 0), tzinfo=FUSO)
    except ValueError:
        return None


def ler_dinheiro(texto: str) -> Decimal | None:
    """Formato brasileiro ('R$ 1.234,56'); '1.234' é mil duzentos e trinta e quatro. Ambíguo ou inválido: None."""
    t = re.sub(r"(?i)^r\$\s*", "", texto.strip())
    if not _DINHEIRO.match(t):
        return None
    if "," in t or re.match(r"^\d{1,3}(?:\.\d{3})+$", t):
        t = t.replace(".", "").replace(",", ".")
    try:
        v = Decimal(t)
    except InvalidOperation:  # pragma: no cover - a expressão regular já garante
        return None
    return v if v < Decimal(10) ** 14 else None


def _modalidade(texto: str) -> str | None:
    """A modalidade escrita no texto ('PE12/2026', 'Pregão Eletrônico'); nenhuma ou mais de uma: None."""
    palavras = set(re.findall(r"[a-z]+", normalizar(texto[:MAX_NUMERO])))
    achadas = [m for m, nomes in MODALIDADES.items() if palavras & set(nomes)]
    return achadas[0] if len(achadas) == 1 else None


def interpretar(celulas: Sequence[str], mapa: Mapping[str, int]) -> Linha:
    bruto = {c: celulas[i].strip() for c, i in mapa.items() if i < len(celulas)}
    r = Linha()
    if v := bruto.get("link_pncp"):
        if m := _PNCP.match(v):
            r.link_pncp = (m.group(1), int(m.group(2)), int(m.group(3)))
        else:
            r.avisos.append("o link não é de um edital do PNCP e foi ignorado")
    if v := bruto.get("link_disputa"):
        if re.match(r"^https://\S+$", v) and len(v) <= 500:
            r.link_disputa = v
        else:
            r.avisos.append("link da disputa ignorado: precisa começar com https://")
    for campo, nome in (("cnpj_empresa", "da empresa"), ("cnpj_orgao", "do órgão")):
        if v := bruto.get(campo):
            limpo = re.sub(r"[^0-9A-Z]", "", v.upper())  # o CNPJ novo pode ter letras
            if limpo.isdigit() and len(limpo) in {12, 13}:
                limpo = limpo.zfill(14)  # o Excel come o zero à esquerda
            if re.fullmatch(r"[0-9A-Z]{12}\d{2}", limpo):
                setattr(r, campo, limpo)
            else:
                r.erros.append(f"CNPJ {nome} inválido")
    if v := bruto.get("numero_edital"):
        if ler_data(v) is not None:
            r.erros.append("o número do edital virou data na planilha: corrija lá")
        else:
            r.numero = chave_numero(v)
            if r.numero is None:
                r.erros.append("número do edital não reconhecido")
    r.modalidade = _modalidade(bruto.get("modalidade", "")) or _modalidade(
        bruto.get("numero_edital", "")
    )
    if v := bruto.get("item"):
        m2 = re.match(r"^(?:item|lote)?\s*(\d{1,6})$", normalizar(v))
        if m2:
            r.item = int(m2.group(1))
        else:
            r.erros.append("número do item não reconhecido")
    r.orgao = bruto.get("orgao") or None
    if v := bruto.get("abertura"):
        lida = ler_data(v)
        if lida is None:
            r.erros.append("data de abertura não reconhecida")
        else:
            r.abertura_dia, r.abertura = lida
    if v := bruto.get("valor_unitario"):
        r.valor_unitario = ler_dinheiro(v)
        if r.valor_unitario is None:
            r.erros.append("valor unitário não reconhecido")
    for campo, limite in LIMITES.items():
        if v := bruto.get(campo):
            if len(v) > limite:
                r.avisos.append(f"{campo} cortado em {limite} caracteres")
            setattr(r, campo, v[:limite])
    if r.link_pncp is None and not r.erros:
        if r.numero is None and r.processo is None:
            r.erros.append("sem número do edital, processo nem link do PNCP")
        elif r.cnpj_orgao is None and r.orgao is None:
            r.erros.append("informe o órgão ou o CNPJ dele: só o número não basta")
    if r.item is None and (r.marca or r.modelo or r.valor_unitario is not None):
        r.avisos.append("marca, modelo e valor só entram com o número do item")
    return r


@dataclass(frozen=True)
class Edital:
    id: str
    id_externo: str
    cnpj_orgao: str
    orgao: str
    numero: str | None
    modalidade: str | None
    processo: str | None
    ano_publicacao: int | None
    abertura: datetime | None
    itens: Mapping[int, str]  # número do item -> id
    municipio: str | None = None
    uf: str | None = None


def _mesmo_numero(linha: tuple[str, int | None], ed: Edital) -> bool:
    chave = chave_numero(ed.numero or "")
    if chave is None or chave[0] != linha[0]:
        return False
    ano = chave[1] or ed.ano_publicacao
    return linha[1] is None or ano is None or ano == linha[1]


def _mesmo_numero_ou_processo(linha: Linha, ed: Edital) -> bool:
    if linha.numero is not None:
        outra = (
            linha.modalidade and ed.modalidade and linha.modalidade not in normalizar(ed.modalidade)
        )
        return not outra and _mesmo_numero(linha.numero, ed)
    alvo = normalizar(linha.processo or "")
    return bool(alvo) and normalizar(ed.processo or "") == alvo


def _mesmo_orgao(linha: Linha, ed: Edital) -> bool:
    if linha.cnpj_orgao:
        return ed.cnpj_orgao == linha.cnpj_orgao
    alvo = normalizar(linha.orgao or "")
    return bool(alvo) and normalizar(ed.orgao) == alvo


def casar(linha: Linha, editais: Sequence[Edital]) -> tuple[Edital | None, str | None]:
    """O único edital que corresponde à linha, ou o motivo de não haver um. Nunca escolhe entre dois."""
    if linha.link_pncp is not None:
        cnpj, ano, seq = linha.link_pncp
        achados = [
            e
            for e in editais
            if re.fullmatch(rf"{cnpj}-\d+-0*{seq}/{ano}", e.id_externo) is not None
        ]
    else:
        achados = [
            e for e in editais if _mesmo_orgao(linha, e) and _mesmo_numero_ou_processo(linha, e)
        ]
    if not achados:
        return None, "edital não encontrado no sistema: importe-o pelo link do PNCP ou pelo PDF"
    if len(achados) > 1:
        return None, "mais de um edital corresponde: informe o link do PNCP nesta linha"
    return achados[0], None


@dataclass
class Avaliacao:
    resultado: Resultado
    motivos: list[str]
    edital_id: str | None = None
    item_id: str | None = None


def avaliar(
    linha: Linha,
    editais: Sequence[Edital],
    cnpj_empresa: str,
    acompanhados: set[str],
    itens_acompanhados: set[str],
    vistos: set[tuple[str, str | None]],
) -> Avaliacao:
    """Classifica a linha. `vistos` guarda (edital, item) das linhas anteriores do mesmo arquivo e é atualizado aqui."""
    if linha.cnpj_empresa is not None and linha.cnpj_empresa != cnpj_empresa:
        return Avaliacao(Resultado.INCONSISTENTE, ["a linha é de outra empresa (CNPJ diferente)"])
    if linha.erros:
        return Avaliacao(Resultado.INCONSISTENTE, [*linha.erros, *linha.avisos])
    edital, motivo = casar(linha, editais)
    if edital is None:
        return Avaliacao(Resultado.INCONSISTENTE, [motivo or "", *linha.avisos])
    if linha.link_pncp is not None and (diferenca := _link_contradiz(linha, edital)):
        return Avaliacao(Resultado.INCONSISTENTE, [diferenca, *linha.avisos])
    item_id = None
    if linha.item is not None:
        item_id = edital.itens.get(linha.item)
        if item_id is None:
            return Avaliacao(
                Resultado.INCONSISTENTE,
                [f"o edital não tem o item {linha.item}", *linha.avisos],
                edital.id,
            )
    motivos = [*linha.avisos, *_avisos_abertura(linha, edital, edital.id in acompanhados)]
    if aviso := _aviso_identificacao(linha, edital):
        motivos.insert(0, aviso)
    chave = (edital.id, item_id)
    if chave in vistos:
        return Avaliacao(
            Resultado.DUPLICADA, ["linha repetida na planilha", *motivos], edital.id, item_id
        )
    vistos.add(chave)
    ja_tem = item_id in itens_acompanhados if item_id else edital.id in acompanhados
    if ja_tem:
        return Avaliacao(Resultado.DUPLICADA, ["já está na agenda", *motivos], edital.id, item_id)
    return Avaliacao(Resultado.NOVA, motivos, edital.id, item_id)


def aberturas_divergentes(
    linhas: Sequence[tuple[Linha, Avaliacao]], acompanhados: set[str]
) -> None:
    """Linhas do mesmo edital (uma por item) têm de concordar na abertura, senão nenhuma entra: escolher seria adivinhar.

    Concordando, a data vale para todas, mesmo que só uma linha a traga: a confirmação grava a da primeira.
    """
    grupos: dict[str, list[tuple[Linha, Avaliacao]]] = {}
    for x, a in linhas:
        casou = a.resultado is not Resultado.INCONSISTENTE and a.edital_id is not None
        if casou and a.edital_id not in acompanhados:
            grupos.setdefault(str(a.edital_id), []).append((x, a))
    for grupo in grupos.values():
        dias = {x.abertura_dia for x, _ in grupo if x.abertura_dia}
        instantes = {x.abertura for x, _ in grupo if x.abertura}
        if len(dias) > 1 or len(instantes) > 1:
            for _, a in grupo:
                a.resultado = Resultado.INCONSISTENTE
                a.motivos.insert(0, "a planilha tem aberturas diferentes para este mesmo edital")
        elif instantes:
            (unica,) = instantes
            for x, _ in grupo:
                x.abertura = unica


def _link_contradiz(linha: Linha, ed: Edital) -> str | None:
    """Link arrastado para baixo no Excel: o resto da linha fala de outro edital."""
    if linha.numero is not None and ed.numero and not _mesmo_numero(linha.numero, ed):
        return f"o link é do edital {ed.numero}, diferente do número escrito na linha"
    if linha.cnpj_orgao is not None and linha.cnpj_orgao != ed.cnpj_orgao:
        return f"o link é de um edital de {ed.orgao}, diferente do CNPJ do órgão na linha"
    return None


def _aviso_identificacao(linha: Linha, ed: Edital) -> str | None:
    """O que a linha não diz e poderia ser de outro edital: a pessoa confere na prévia."""
    local = f"{ed.orgao} ({ed.municipio or '?'}/{ed.uf or '?'})"
    if linha.link_pncp is not None:
        outro = linha.orgao is not None and normalizar(linha.orgao) != normalizar(ed.orgao)
        return f"o link é de {local}: confira com o órgão escrito na linha" if outro else None
    falta = []
    if linha.numero is not None:
        falta += ["o ano"] if linha.numero[1] is None else []
        falta += ["a modalidade"] if not (linha.modalidade and ed.modalidade) else []
    falta += ["o CNPJ do órgão"] if linha.cnpj_orgao is None else []
    if not falta:
        return None
    numero = " ".join(x for x in (ed.modalidade, ed.numero) if x) or f"processo {ed.processo}"
    return f"confira se é {numero}, {local}: não deu para comparar {', '.join(falta)}"


def _avisos_abertura(linha: Linha, edital: Edital, acompanhado: bool) -> list[str]:
    """A data da planilha nunca troca a do edital: a diferença é mostrada para a pessoa conferir."""
    if linha.abertura_dia is None:
        return []
    if edital.abertura is not None:
        do_edital = edital.abertura.astimezone(FUSO)
        difere = (
            do_edital != linha.abertura
            if linha.abertura is not None
            else do_edital.date() != linha.abertura_dia
        )
        if difere:
            return [
                f"a abertura da planilha difere da do edital ({do_edital:%d/%m/%Y %H:%M}); vale a do edital até você conferir"
            ]
        return []
    if acompanhado:
        return ["o edital já está na agenda: a abertura da planilha não é aplicada, confira lá"]
    if linha.abertura is None:
        return ["abertura sem horário na planilha: informe-a no acompanhamento"]
    return ["o edital não tem abertura: entra a da planilha, a confirmar"]
