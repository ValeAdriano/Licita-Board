"""PDF de edital enviado por upload, reescrito antes de ir para `pub` (spec 04 §13, T10.2/T10.3).

Só as páginas passam, com chaves e anotações de lista branca: sai o que identifica quem enviou (Info, XMP do
documento, das páginas e dos XObjects, `PieceInfo`, comentários, assinatura digital) e o que é ativo contra quem
abre (JavaScript, ações da página, anexos embutidos, formulários). Fica de fora: EXIF dentro de JPEG embutido.
Roda em processo filho com tempo e memória limitados (PDF hostil não prende o worker).
"""

import io
import resource
import subprocess
import sys
from typing import Any

from pypdf import PdfReader, PdfWriter
from pypdf.generic import (
    ArrayObject,
    DictionaryObject,
    FloatObject,
    NameObject,
    StreamObject,
    TextStringObject,
)

MAX_PAGINAS = 3000
LIMITE_SEGUNDOS = 120
LIMITE_MEMORIA = 1024 * 1024 * 1024

_PAGINA = {"/Type", "/Parent", "/Resources", "/MediaBox", "/CropBox", "/BleedBox", "/TrimBox", "/ArtBox",
           "/Rotate", "/Contents", "/Annots", "/UserUnit", "/Group"}  # fmt: skip
# identidade e conteúdo ativo: saem de qualquer objeto alcançável pela página
_SUJOS = (
    "/Metadata",
    "/PieceInfo",
    "/LastModified",
    "/AA",
    "/A",
    "/JS",
    "/OpenAction",
    "/EF",
    "/RF",
    "/FS",
    "/Annots",
    "/Names",
    "/AcroForm",
)
_ARQUIVOS = {"/Filespec", "/EmbeddedFile"}


class PdfRecusado(ValueError):
    """PDF ilegível, com senha, grande demais ou que demorou demais: nunca publica o original."""


def _numeros(v: Any) -> ArrayObject | None:
    v = v.get_object() if v is not None else None
    if not isinstance(v, ArrayObject) or not all(
        isinstance(n.get_object(), (int, float)) for n in v
    ):
        return None
    return ArrayObject([FloatObject(n.get_object()) for n in v])


def _link_limpo(a: Any) -> DictionaryObject | None:
    """Link refeito do zero: só para site http(s), com retângulo numérico. Salto para página não passa
    (o destino pode apontar para objeto arbitrário com ação), nem `/Next` ou qualquer outra chave."""
    anot = a.get_object()
    acao = anot.get("/A")
    acao = acao.get_object() if acao is not None else None
    if (
        anot.get("/Subtype") != "/Link"
        or not isinstance(acao, DictionaryObject)
        or acao.get("/S") != "/URI"
    ):
        return None
    uri, rect = acao.get("/URI"), _numeros(anot.get("/Rect"))
    if (
        not isinstance(uri, str)
        or not uri.lower().startswith(("https://", "http://"))
        or rect is None
    ):
        return None
    link = _dic(Type=NameObject("/Annot"), Subtype=NameObject("/Link"), Rect=rect,
                A=_dic(S=NameObject("/URI"), URI=TextStringObject(uri)))  # fmt: skip
    for k in ("/Border", "/QuadPoints"):
        if (n := _numeros(anot.get(k))) is not None:
            link[NameObject(k)] = n
    return link


def _dic(**kv: Any) -> DictionaryObject:
    return DictionaryObject({NameObject("/" + k): v for k, v in kv.items()})


def _limpar_grafo(raiz: Any) -> None:
    """Tira `_SUJOS` de todo dicionário/stream alcançável (fontes, padrões, SMask, Properties, XObjects...)."""
    pilha, vistos = [raiz], set()
    while pilha:
        obj = pilha.pop()
        obj = obj.get_object() if obj is not None else None
        if id(obj) in vistos:
            continue
        vistos.add(id(obj))
        if isinstance(obj, DictionaryObject):  # StreamObject também é DictionaryObject
            if obj.get("/Type") in _ARQUIVOS:  # anexo pendurado sob outro nome: esvazia
                obj.clear()
                if isinstance(obj, StreamObject):
                    obj.set_data(b"")
                continue
            for k in _SUJOS:
                obj.pop(k, None)
            pilha.extend(v for k, v in obj.items() if k != "/Parent")
        elif isinstance(obj, ArrayObject):
            pilha.extend(obj)


def limpar_pdf(dados: bytes) -> bytes:
    leitor = PdfReader(io.BytesIO(dados))
    if leitor.is_encrypted and not leitor.decrypt(""):
        raise PdfRecusado("PDF protegido por senha")
    if len(leitor.pages) > MAX_PAGINAS:
        raise PdfRecusado("PDF com páginas demais")
    w = PdfWriter()
    for p in leitor.pages:
        pg = w.add_page(p)
        for k in [k for k in pg if k not in _PAGINA]:
            del pg[k]
        links = [x for x in (_link_limpo(a) for a in pg.get("/Annots") or []) if x is not None]
        if links:
            pg[NameObject("/Annots")] = ArrayObject([w._add_object(x) for x in links])
        else:
            pg.pop("/Annots", None)
        _limpar_grafo(pg.get("/Resources"))
        _limpar_grafo(pg.get("/Group"))
        _limpar_grafo(pg.get("/Contents"))
    w.metadata = None
    w.compress_identical_objects(remove_duplicates=False, remove_unreferenced=True)
    saida = io.BytesIO()
    w.write(saida)
    return saida.getvalue()


def _limitar() -> None:
    try:
        resource.setrlimit(resource.RLIMIT_AS, (LIMITE_MEMORIA, LIMITE_MEMORIA))
    except (ValueError, OSError):  # macOS não aplica RLIMIT_AS; em produção (Linux) vale
        pass


def limpar_em_processo(dados: bytes) -> bytes:
    try:
        r = subprocess.run(
            [sys.executable, "-I", "-m", "worker.pesquisa.limpeza_pdf"],
            input=dados, capture_output=True, timeout=LIMITE_SEGUNDOS, check=False, preexec_fn=_limitar,
        )  # fmt: skip
    except subprocess.TimeoutExpired as e:
        raise PdfRecusado("PDF demorou demais para ser lido") from e
    if r.returncode != 0 or not r.stdout.startswith(b"%PDF"):
        raise PdfRecusado("PDF ilegível")
    return r.stdout


if __name__ == "__main__":
    sys.stdout.buffer.write(limpar_pdf(sys.stdin.buffer.read()))
