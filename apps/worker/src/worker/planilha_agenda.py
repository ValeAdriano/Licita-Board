"""Jobs `ler_importacao_agenda` e `previa_importacao_agenda` (Fase 05, RF-05.13): planilha da agenda.

O primeiro lê só VALORES do .xlsx já liberado pela Fase 03 (nunca fórmula nem macro), guarda cada linha como veio e
sugere o mapeamento. O segundo, com o mapeamento confirmado pela pessoa, classifica cada linha por código puro
(`rules/planilha_agenda.py`). Nenhum dos dois toca na agenda: quem grava é `priv.confirmar_importacao_agenda`.
O conteúdo da planilha é dado, nunca instrução, e nunca vai para o log.
"""

import io
import json
import logging
import zipfile
from dataclasses import dataclass, field
from datetime import date, datetime, time
from decimal import Decimal
from typing import Any
from xml.parsers import expat

import psycopg
from psycopg.rows import dict_row

from worker.documentos import Armazenamento
from worker.rules.alertas import FUSO
from worker.rules.planilha_agenda import (
    Edital,
    Linha,
    Resultado,
    aberturas_divergentes,
    avaliar,
    interpretar,
    normalizar,
    sugerir_mapeamento,
)

log = logging.getLogger("worker.planilha_agenda")
XLSX = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
MAX_LINHAS = 2_000  # a confirmação grava tudo num comando só (cerca de 2 ms por linha; a API tem limite de 15 s)
MAX_COLUNAS = 60
MAX_CELULA = 5_000
MAX_CARACTERES = (
    20_000_000  # um texto compartilhado repetido em milhares de células não enche o banco
)
MAX_DESCOMPACTADO = 40 * 1024 * 1024
MAX_NOS = 2_000_000  # elementos e atributos do XML: a biblioteca monta a linha inteira na memória antes de cortar
MAX_INDICE_LINHA = 100_000  # a biblioteca gera uma linha vazia para cada índice pulado
MAX_ABAS = 50
COLUNAS_CONFERIDAS = (
    300  # até onde procuramos dado além de MAX_COLUNAS para recusar em vez de perder
)
LINHAS_ATE_CABECALHO = 30


class PlanilhaRecusada(Exception):
    """Motivo pronto para a pessoa ler; nada do conteúdo entra na mensagem."""


@dataclass
class Planilha:
    aba: str
    colunas: list[str]
    linhas: list[tuple[int, list[str]]]
    abas_ignoradas: list[str] = field(default_factory=list)


def _texto(v: Any) -> str:
    """Célula como texto. Número decimal sai com vírgula, como a pessoa o lê, para '1.234' de texto ser milhar."""
    if v is None:
        return ""
    if isinstance(v, bool):
        return "Sim" if v else "Não"
    if isinstance(v, datetime):
        return v.strftime("%Y-%m-%d" if v.time() == time(0, 0) else "%Y-%m-%dT%H:%M")
    if isinstance(v, date):
        return v.isoformat()
    if isinstance(v, time):
        return v.strftime("%H:%M")
    if isinstance(v, float):
        d = Decimal(repr(v))
        return str(int(d)) if d == d.to_integral_value() else format(d, "f").replace(".", ",")
    return str(v).replace("\x00", "").strip()


def _conferir_xml(z: zipfile.ZipFile) -> None:
    """Recusa planilha hostil ANTES da biblioteca, que monta árvores na memória. Leitura em fluxo: memória constante.

    Confere toda parte do arquivo, qualquer que seja o nome: a biblioteca segue os vínculos internos, não a extensão.
    """
    nos = 0
    celula: dict[str, Any] = {}

    def abre(nome: str, atributos: dict[str, str]) -> None:
        nonlocal nos
        nos += 1 + len(atributos)
        if nos > MAX_NOS:
            raise PlanilhaRecusada(
                "planilha com dados ou formatação demais: copie só a agenda para um arquivo novo"
            )
        local = nome.rpartition(":")[2]
        if local == "row" and (r := atributos.get("r")) is not None:
            if not (r.isascii() and r.isdigit()) or len(r) > 6 or int(r) > MAX_INDICE_LINHA:
                raise PlanilhaRecusada(f"planilha com dados depois da linha {MAX_INDICE_LINHA}")
        elif local == "c":
            celula.update(formula=False, valor=atributos.get("t") == "str", em_v=False)
        elif local == "f" and celula:
            celula["formula"] = True
        elif local == "v" and celula:
            celula["em_v"] = True

    def texto(_: str) -> None:
        if celula.get("em_v"):
            celula["valor"] = True

    def fecha(nome: str) -> None:
        local = nome.rpartition(":")[2]
        if local == "v":
            celula["em_v"] = False
        elif local == "c":
            if celula.get("formula") and not celula.get("valor"):
                raise PlanilhaRecusada(
                    "há fórmulas sem o resultado salvo: abra no Excel, salve e envie de novo"
                )
            celula.clear()

    def doctype(*_: Any) -> None:
        raise PlanilhaRecusada("não foi possível ler a planilha")

    for parte in z.infolist():
        p = expat.ParserCreate()
        p.StartElementHandler, p.EndElementHandler = abre, fecha
        p.CharacterDataHandler, p.StartDoctypeDeclHandler = texto, doctype
        celula.clear()
        with z.open(parte) as f:
            try:
                p.ParseFile(f)
            except expat.ExpatError:
                continue  # imagem ou XML quebrado: a biblioteca, que usa o mesmo leitor, também não passa daqui


def ler_planilha(dados: bytes) -> Planilha:
    from openpyxl import load_workbook  # noqa: PLC0415

    try:
        with zipfile.ZipFile(io.BytesIO(dados)) as z:
            partes = z.infolist()
            if sum(p.file_size for p in partes) > MAX_DESCOMPACTADO:
                raise PlanilhaRecusada("planilha grande demais")
            _conferir_xml(z)
    except PlanilhaRecusada:
        raise
    except Exception as e:  # zip corrompido, com senha ou com compressão desconhecida
        raise PlanilhaRecusada("não foi possível abrir a planilha") from e
    if any(p.filename.lower().endswith("vbaproject.bin") for p in partes):
        raise PlanilhaRecusada("planilha com macro não é aceita: salve como .xlsx")
    try:
        wb = load_workbook(io.BytesIO(dados), read_only=True, data_only=True)
        abas = [
            a
            for a in wb.worksheets
            if a.sheet_state == "visible" and hasattr(a, "reset_dimensions")
        ]
        if len(abas) > MAX_ABAS:
            raise PlanilhaRecusada(f"planilha com mais de {MAX_ABAS} abas")
        primeira: tuple[str, tuple[list[str], list[tuple[int, list[str]]]]] | None = None
        ignoradas: list[str] = []
        for a in abas:
            nome = str(a.title)[:100]
            if primeira is not None:  # as outras só são citadas: não são guardadas nem têm limite
                ignoradas += [nome] if _tem_linhas(a) else []
            elif (lida := _ler_aba(a)) is not None:
                primeira = (nome, lida)
        wb.close()
    except PlanilhaRecusada:
        raise
    except Exception as e:  # XML malformado, data impossível: a biblioteca lança tipos variados
        raise PlanilhaRecusada("não foi possível ler a planilha") from e
    if primeira is None:
        raise PlanilhaRecusada("nenhuma aba com cabeçalho e linhas foi encontrada")
    return Planilha(primeira[0], *primeira[1], ignoradas)


def _tem_linhas(ws: Any) -> bool:
    """Duas linhas preenchidas bastam para citar a aba como não lida."""
    ws.reset_dimensions()
    cheias = (r for r in ws.iter_rows(max_col=MAX_COLUNAS, values_only=True) if any(r))
    return next(cheias, None) is not None and next(cheias, None) is not None


def _ler_aba(ws: Any) -> tuple[list[str], list[tuple[int, list[str]]]] | None:
    ws.reset_dimensions()  # a dimensão declarada pode mentir e esconder linhas
    linhas: list[tuple[int, list[str]]] = []
    total = 0
    for n, row in enumerate(ws.iter_rows(max_col=COLUNAS_CONFERIDAS, values_only=True), start=1):
        # antes de converter: um texto gigante repetido na linha viraria uma cópia por célula
        if any(isinstance(c, str) and len(c) > MAX_CELULA for c in row):
            raise PlanilhaRecusada(f"célula com texto longo demais na linha {n}")
        celulas = [_texto(c) for c in row]
        if not any(celulas):
            continue
        if any(celulas[MAX_COLUNAS:]):
            raise PlanilhaRecusada(f"planilha com mais de {MAX_COLUNAS} colunas")
        total += sum(len(c) for c in celulas)
        linhas.append((n, celulas[:MAX_COLUNAS]))
        if len(linhas) > MAX_LINHAS + LINHAS_ATE_CABECALHO or total > MAX_CARACTERES:
            raise PlanilhaRecusada(f"planilha com mais de {MAX_LINHAS} linhas: divida o arquivo")
    k = _posicao_cabecalho([c for _, c in linhas[:LINHAS_ATE_CABECALHO]])
    if k is None or len(linhas) == k + 1:
        return None
    if len(linhas) - k - 1 > MAX_LINHAS:
        raise PlanilhaRecusada(f"planilha com mais de {MAX_LINHAS} linhas: divida o arquivo")
    largura = max(max(i for i, c in enumerate(cs) if c) for _, cs in linhas[k:]) + 1
    cab = linhas[k][1][:largura]
    colunas = [c[:200] or f"Coluna {i + 1} (sem título)" for i, c in enumerate(cab)]
    return colunas, [(n, cs[:largura]) for n, cs in linhas[k + 1 :]]


def _posicao_cabecalho(primeiras: list[list[str]]) -> int | None:
    """Primeira linha em que dois títulos são reconhecidos; senão, a primeira com três células preenchidas."""
    for k, cs in enumerate(primeiras):
        if len(sugerir_mapeamento([c[:200] for c in cs])) >= 2:
            return k
    return next((k for k, cs in enumerate(primeiras) if sum(map(bool, cs)) >= 3), None)


def _importacao(
    conn: psycopg.Connection[Any], importacao_id: str, status: str, empresa_job: Any
) -> dict[str, Any] | None:
    """Trava a importação até o fim da transação. Nunca confia no payload: tem de ser da empresa do job (T2)."""
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select i.id, i.empresa_id, i.documento_id, i.versao_id, i.mapeamento, e.cnpj "
            "from priv.importacoes_agenda i join core.empresas e on e.id = i.empresa_id "
            "where i.id = %s and i.empresa_id = %s and i.status = %s and i.deleted_at is null for update of i",
            (importacao_id, empresa_job, status),
        )
        return cur.fetchone()


def _falhar(conn: psycopg.Connection[Any], importacao_id: str, motivo: str) -> str:
    conn.execute(
        "update priv.importacoes_agenda set status = 'falhou', erro = %s where id = %s",
        (motivo, importacao_id),
    )
    conn.commit()
    return "falhou"


def ler(
    conn: psycopg.Connection[Any], importacao_id: str, s3: Armazenamento, empresa_job: Any
) -> str:
    imp = _importacao(conn, importacao_id, "enviada", empresa_job)
    if imp is None:
        conn.rollback()
        return "ja_processada"
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select v.arquivo_chave, v.tipo_real from priv.documento_versoes v "
            "join priv.documentos d on d.id = v.documento_id and d.empresa_id = v.empresa_id and d.deleted_at is null "
            "join pub.tipos_documento t on t.id = d.tipo_id and t.slug = 'agenda_planilha' "
            "where v.id = %s and v.documento_id = %s and v.empresa_id = %s and v.status_arquivo = 'liberado'",
            (imp["versao_id"], imp["documento_id"], imp["empresa_id"]),
        )
        v = cur.fetchone()
    if v is None:
        return _falhar(conn, importacao_id, "arquivo não liberado")
    if v["tipo_real"] != XLSX:
        return _falhar(conn, importacao_id, "a planilha tem de ser .xlsx")
    try:
        p = ler_planilha(s3.ler(v["arquivo_chave"]))  # falha do S3 sobe: o job volta à fila
    except PlanilhaRecusada as e:
        return _falhar(conn, importacao_id, str(e))
    with conn.cursor() as cur:
        cur.executemany(
            "insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados) values (%s, %s, %s, %s::jsonb)",
            [
                (imp["empresa_id"], importacao_id, n, json.dumps(cs, ensure_ascii=False))
                for n, cs in p.linhas
            ],
        )
    conn.execute(
        "update priv.importacoes_agenda set status = 'lida', erro = null, aba = %s, abas_ignoradas = %s, colunas = %s::jsonb, "
        "mapeamento = %s::jsonb, resumo = %s::jsonb where id = %s",
        (p.aba, p.abas_ignoradas, json.dumps(p.colunas, ensure_ascii=False), json.dumps(sugerir_mapeamento(p.colunas)),
         json.dumps({"lidas": len(p.linhas)}), importacao_id),
    )  # fmt: skip
    conn.commit()
    return "lida"


def _editais(conn: psycopg.Connection[Any], linhas: list[Linha]) -> list[Edital]:
    """Só os editais dos órgãos citados na planilha (pelo CNPJ da coluna ou do link, ou pelo nome igual)."""
    cnpjs = {x.cnpj_orgao for x in linhas if x.cnpj_orgao} | {
        x.link_pncp[0] for x in linhas if x.link_pncp
    }
    nomes = {normalizar(x.orgao) for x in linhas if x.orgao and not x.cnpj_orgao}
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute("select id, cnpj, razao_social from pub.orgaos")
        orgaos = [
            o["id"]
            for o in cur
            if o["cnpj"] in cnpjs or (nomes and normalizar(o["razao_social"]) in nomes)
        ]
        cur.execute(
            "select e.id, e.id_externo, o.cnpj, o.razao_social, o.municipio, o.uf, e.numero_edital, e.modalidade, e.processo, e.data_publicacao, e.data_encerramento_propostas, "
            "(select jsonb_object_agg(i.numero_item, i.id) from pub.edital_itens i "
            "  where i.edital_id = e.id and i.tipo = 'item' and i.versao_final is null) as itens "
            "from pub.editais e join pub.orgaos o on o.id = e.orgao_id where e.orgao_id = any (%s)",
            (orgaos,),
        )
        return [
            Edital(
                id=str(r["id"]),
                id_externo=r["id_externo"],
                cnpj_orgao=r["cnpj"],
                orgao=r["razao_social"],
                numero=r["numero_edital"],
                modalidade=r["modalidade"],
                processo=r["processo"],
                ano_publicacao=r["data_publicacao"].astimezone(FUSO).year
                if r["data_publicacao"]
                else None,
                abertura=r["data_encerramento_propostas"],
                itens={int(k): v for k, v in (r["itens"] or {}).items()},
                municipio=r["municipio"],
                uf=r["uf"],
            )
            for r in cur
        ]


def _valores(x: Linha) -> dict[str, str]:
    """O que a confirmação grava. Dinheiro como texto decimal; abertura só com horário escrito."""
    v = {
        "portal": x.portal,
        "link_disputa": x.link_disputa,
        "marca": x.marca,
        "modelo": x.modelo,
        "observacoes": x.observacoes,
        "valor_unitario": str(x.valor_unitario) if x.valor_unitario is not None else None,
        "abertura": x.abertura.isoformat() if x.abertura else None,
    }
    return {k: t for k, t in v.items() if t}


def previa(conn: psycopg.Connection[Any], importacao_id: str, empresa_job: Any) -> str:
    imp = _importacao(conn, importacao_id, "calculando", empresa_job)
    if imp is None:
        conn.rollback()
        return "ja_processada"
    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(
            "select id, dados from priv.importacao_agenda_linhas where importacao_id = %s order by linha",
            (importacao_id,),
        )
        linhas = [(r["id"], interpretar(r["dados"], imp["mapeamento"])) for r in cur.fetchall()]
        cur.execute(
            "select edital_id from priv.acompanhamentos where empresa_id = %s and deleted_at is null",
            (imp["empresa_id"],),
        )
        acompanhados = {str(r["edital_id"]) for r in cur}
        cur.execute(
            "select item_id from priv.participacoes where empresa_id = %s and deleted_at is null",
            (imp["empresa_id"],),
        )
        itens = {str(r["item_id"]) for r in cur}
    editais = _editais(conn, [x for _, x in linhas])
    vistos: set[tuple[str, str | None]] = set()
    contagem = dict.fromkeys(Resultado, 0)
    gravar = []
    avaliadas = [
        (x, avaliar(x, editais, imp["cnpj"], acompanhados, itens, vistos)) for _, x in linhas
    ]
    aberturas_divergentes(avaliadas, acompanhados)
    for (lid, _), (x, a) in zip(linhas, avaliadas, strict=True):
        contagem[a.resultado] += 1
        gravar.append(
            (a.resultado.value, a.motivos, a.edital_id, a.item_id, json.dumps(_valores(x), ensure_ascii=False), lid)
        )  # fmt: skip
    with conn.cursor() as cur:
        cur.executemany(
            "update priv.importacao_agenda_linhas set resultado = %s, motivos = %s, edital_id = %s, item_id = %s, valores = %s::jsonb where id = %s",
            gravar,
        )
    resumo = {
        "lidas": len(linhas),
        "novas": contagem[Resultado.NOVA],
        "duplicadas": contagem[Resultado.DUPLICADA],
        "inconsistentes": contagem[Resultado.INCONSISTENTE],
    }
    conn.execute(
        "update priv.importacoes_agenda set status = 'previa', resumo = %s::jsonb where id = %s",
        (json.dumps(resumo), importacao_id),
    )
    conn.commit()
    log.info("prévia da planilha", extra={"ctx": {"importacao_id": importacao_id, **resumo}})
    return "previa"
