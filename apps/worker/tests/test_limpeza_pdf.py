"""PDF de edital enviado: sai sem o que identifica quem enviou e sem conteúdo ativo (T10.2/T10.3)."""

import io
from typing import Any

import pytest
from pypdf import PdfReader, PdfWriter
from pypdf.generic import (
    ArrayObject,
    DecodedStreamObject,
    DictionaryObject,
    NameObject,
    NumberObject,
    TextStringObject,
)

from worker.pesquisa.limpeza_pdf import PdfRecusado, limpar_em_processo, limpar_pdf


def _d(**kv: Any) -> DictionaryObject:
    return DictionaryObject({NameObject("/" + k): v for k, v in kv.items()})


def pdf_sujo() -> bytes:
    w = PdfWriter()
    pg = w.add_blank_page(200, 200)
    xmp = w._add_object(DecodedStreamObject())
    form = DecodedStreamObject()
    form.update(_d(Type=NameObject("/XObject"), Subtype=NameObject("/Form"),
                   BBox=ArrayObject([NumberObject(0)] * 4), Metadata=xmp, PieceInfo=_d()))  # fmt: skip
    pg[NameObject("/Resources")] = _d(XObject=_d(Fm1=w._add_object(form)))
    js = _d(S=NameObject("/JavaScript"), JS=TextStringObject("app.alert(1)"))
    anots = [
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/Text"), T=TextStringObject("Fulano"),
           Contents=TextStringObject("nota")),
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/FileAttachment"),
           FS=_d(Type=NameObject("/Filespec"), F=TextStringObject("custos.xlsx"))),
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/Link"), Rect=ArrayObject([NumberObject(0), NumberObject(0), NumberObject(10), NumberObject(10)]), A=js),
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/Link"), Rect=ArrayObject([NumberObject(0), NumberObject(0), NumberObject(10), NumberObject(10)]), T=TextStringObject("Fulano"),
           A=_d(S=NameObject("/URI"), URI=TextStringObject("https://exemplo.gov.br"))),
    ]  # fmt: skip
    pg[NameObject("/Annots")] = ArrayObject([w._add_object(a) for a in anots])
    pg[NameObject("/AA")] = _d(O=js)
    pg[NameObject("/Metadata")] = xmp
    pg[NameObject("/PieceInfo")] = _d()
    w.add_metadata({"/Author": "Fulano da Silva", "/Creator": "Word da Empresa X"})
    w._root_object[NameObject("/Metadata")] = xmp
    b = io.BytesIO()
    w.write(b)
    return b.getvalue()


def _confere_limpo(limpo: bytes) -> None:
    r = PdfReader(io.BytesIO(limpo))
    assert r.metadata is None and "/ID" not in r.trailer
    assert set(r.trailer["/Root"].keys()) == {"/Type", "/Pages"}
    [pg] = r.pages
    assert not {"/AA", "/Metadata", "/PieceInfo"} & set(pg.keys())
    [link] = [
        a.get_object() for a in pg["/Annots"]
    ]  # só o link para site; comentário, anexo e JS saem
    assert link["/A"]["/URI"] == "https://exemplo.gov.br" and "/T" not in link
    fm = pg["/Resources"]["/XObject"]["/Fm1"].get_object()
    assert "/Metadata" not in fm and "/PieceInfo" not in fm
    assert b"Fulano" not in limpo and b"alert" not in limpo and b"custos" not in limpo


def test_limpar_pdf_tira_identidade_e_conteudo_ativo() -> None:
    _confere_limpo(limpar_pdf(pdf_sujo()))


def test_limpar_em_processo_faz_o_mesmo_e_recusa_lixo() -> None:
    _confere_limpo(limpar_em_processo(pdf_sujo()))
    with pytest.raises(PdfRecusado):
        limpar_em_processo(b"%PDF-1.7 nada aqui")


def test_pdf_com_senha_e_recusado() -> None:
    w = PdfWriter()
    w.add_blank_page(100, 100)
    w.encrypt("segredo-de-teste")
    b = io.BytesIO()
    w.write(b)
    with pytest.raises(PdfRecusado):
        limpar_pdf(b.getvalue())


def test_link_com_acao_encadeada_ou_esquema_perigoso_e_metadado_fundo_no_grafo() -> None:
    w = PdfWriter()
    pg = w.add_blank_page(200, 200)
    js = _d(S=NameObject("/JavaScript"), JS=TextStringObject("app.alert(1)"))
    uri = _d(S=NameObject("/URI"), URI=TextStringObject("https://exemplo.gov.br"), Next=js)
    ruim = _d(S=NameObject("/URI"), URI=TextStringObject("javascript:alert(1)"))
    anots = [
        _d(
            Type=NameObject("/Annot"),
            Subtype=NameObject("/Link"),
            Rect=ArrayObject(
                [NumberObject(0), NumberObject(0), NumberObject(10), NumberObject(10)]
            ),
            A=a,
        )
        for a in (uri, ruim)
    ]
    pg[NameObject("/Annots")] = ArrayObject([w._add_object(a) for a in anots])
    xmp = w._add_object(DecodedStreamObject())
    fundo = DecodedStreamObject()
    fundo.update(_d(Type=NameObject("/XObject"), Subtype=NameObject("/Form"), Metadata=xmp,
                    BBox=ArrayObject([NumberObject(0)] * 4)))  # fmt: skip
    smask = _d(Type=NameObject("/Mask"), G=w._add_object(fundo))
    pg[NameObject("/Resources")] = _d(
        Pattern=_d(P1=w._add_object(_d(PatternType=NumberObject(1), PieceInfo=_d()))),
        ExtGState=_d(G1=_d(SMask=smask)),
        Font=_d(F1=_d(Type=NameObject("/Font"), Metadata=xmp)),
    )
    b = io.BytesIO()
    w.write(b)
    r = PdfReader(io.BytesIO(limpar_pdf(b.getvalue())))
    [link] = [a.get_object() for a in r.pages[0]["/Annots"]]
    assert dict(link["/A"]) == {"/S": "/URI", "/URI": "https://exemplo.gov.br"}  # sem /Next
    rec = r.pages[0]["/Resources"]
    assert "/PieceInfo" not in rec["/Pattern"]["/P1"].get_object()
    assert "/Metadata" not in rec["/ExtGState"]["/G1"]["/SMask"]["/G"].get_object()
    assert "/Metadata" not in rec["/Font"]["/F1"]


def test_salto_para_pagina_nao_passa_nem_leva_objeto_orfao_com_acao() -> None:
    w = PdfWriter()
    pg = w.add_blank_page(200, 200)
    orfa = w._add_object(_d(Type=NameObject("/Page"), Metadata=_d(Author=TextStringObject("Fulano")),
                            AA=_d(O=_d(S=NameObject("/JavaScript"), JS=TextStringObject("app.alert(1)")))))  # fmt: skip
    rect = ArrayObject([NumberObject(0), NumberObject(0), NumberObject(10), NumberObject(10)])
    anots = [
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/Link"), Rect=rect, Dest=ArrayObject([orfa, NameObject("/Fit")])),
        _d(Type=NameObject("/Annot"), Subtype=NameObject("/Link"), Rect=rect,
           A=_d(S=NameObject("/GoTo"), D=ArrayObject([orfa, NameObject("/Fit")]))),
    ]  # fmt: skip
    pg[NameObject("/Annots")] = ArrayObject([w._add_object(a) for a in anots])
    b = io.BytesIO()
    w.write(b)
    limpo = limpar_pdf(b.getvalue())
    assert "/Annots" not in PdfReader(io.BytesIO(limpo)).pages[0]
    assert b"Fulano" not in limpo and b"JavaScript" not in limpo


def test_anexo_pendurado_nos_recursos_e_esvaziado() -> None:
    w = PdfWriter()
    pg = w.add_blank_page(200, 200)
    arq = DecodedStreamObject()
    arq.set_data(b"planilha de custos da Empresa X")
    arq.update(_d(Type=NameObject("/EmbeddedFile")))
    fs = _d(
        Type=NameObject("/Filespec"), F=TextStringObject("custos.xlsx"), EF=_d(F=w._add_object(arq))
    )
    pg[NameObject("/Resources")] = _d(
        XObject=_d(X1=w._add_object(fs)),
        Font=_d(F1=_d(Type=NameObject("/Font"), FS=w._add_object(fs))),
    )
    b = io.BytesIO()
    w.write(b)
    limpo = limpar_pdf(b.getvalue())
    assert b"Empresa X" not in limpo and b"custos" not in limpo
