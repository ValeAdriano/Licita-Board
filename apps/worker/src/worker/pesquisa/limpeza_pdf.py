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
from pypdf.generic import ArrayObject, DictionaryObject, NameObject, StreamObject

MAX_PAGINAS = 3000
LIMITE_SEGUNDOS = 120
LIMITE_MEMORIA = 1024 * 1024 * 1024

_PAGINA = {"/Type", "/Parent", "/Resources", "/MediaBox", "/CropBox", "/BleedBox", "/TrimBox", "/ArtBox",
           "/Rotate", "/Contents", "/Annots", "/UserUnit", "/Group"}  # fmt: skip
_LINK = {"/Type", "/Subtype", "/Rect", "/Border", "/QuadPoints", "/Dest", "/A"}
_ACOES_LINK = {"/URI", "/GoTo"}
_SUJOS = ("/Metadata", "/PieceInfo", "/LastModified")


class PdfRecusado(ValueError):
    """PDF ilegível, com senha, grande demais ou que demorou demais: nunca publica o original."""


def _link_limpo(a: Any) -> DictionaryObject | None:
    anot = a.get_object()
    if anot.get("/Subtype") != "/Link":
        return None
    acao = anot.get("/A")
    if acao is not None and acao.get_object().get("/S") not in _ACOES_LINK:
        return None
    return DictionaryObject({NameObject(k): v for k, v in anot.items() if k in _LINK})


def _limpar_recursos(rec: Any, vistos: set[int]) -> None:
    rec = rec.get_object() if rec is not None else None
    if not isinstance(rec, DictionaryObject) or id(rec) in vistos:
        return
    vistos.add(id(rec))
    xobjs = rec.get("/XObject")
    for x in xobjs.get_object().values() if xobjs is not None else []:
        obj = x.get_object()
        if isinstance(obj, (DictionaryObject, StreamObject)):
            for k in _SUJOS:
                obj.pop(k, None)
            _limpar_recursos(obj.get("/Resources"), vistos)


def limpar_pdf(dados: bytes) -> bytes:
    leitor = PdfReader(io.BytesIO(dados))
    if leitor.is_encrypted and not leitor.decrypt(""):
        raise PdfRecusado("PDF protegido por senha")
    if len(leitor.pages) > MAX_PAGINAS:
        raise PdfRecusado("PDF com páginas demais")
    w = PdfWriter()
    vistos: set[int] = set()
    for p in leitor.pages:
        pg = w.add_page(p)
        for k in [k for k in pg if k not in _PAGINA]:
            del pg[k]
        links = [x for x in (_link_limpo(a) for a in pg.get("/Annots") or []) if x is not None]
        if links:
            pg[NameObject("/Annots")] = ArrayObject([w._add_object(x) for x in links])
        else:
            pg.pop("/Annots", None)
        _limpar_recursos(pg.get("/Resources"), vistos)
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
