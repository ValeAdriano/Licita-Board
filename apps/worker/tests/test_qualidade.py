"""Verificações de qualidade (puras, spec fase-13 §3.1): sem I/O, "agora" entra por parâmetro."""

from dataclasses import FrozenInstanceError
from datetime import UTC, date, datetime, timedelta

import pytest

from worker.rules.qualidade import (
    Achado,
    Alerta,
    AmostraEdital,
    ContagemJob,
    EditalRef,
    Ficha,
    Fonte,
    Pendencia,
    Prazo,
    Produto,
    alertas_nao_enviados,
    documentos_pendentes,
    editais_duplicados,
    editais_nao_encontrados,
    fichas_desatualizadas,
    fontes_com_erro,
    jobs_falhando,
    prazos_divergentes,
    produtos_classificacao_suspeita,
)

AGORA = datetime(2026, 12, 7, 12, 0, tzinfo=UTC)
HOJE = date(2026, 12, 7)
A, B = "empresa-a", "empresa-b"
PROIBIDAS = {"objeto", "descricao", "nome", "razao_social", "texto"}


def test_achado_e_imutavel() -> None:
    a = Achado("x", "alta", None, "t", "1", {})
    with pytest.raises(FrozenInstanceError):
        a.codigo = "y"  # type: ignore[misc]


def test_editais_nao_encontrados() -> None:
    pub = AGORA - timedelta(hours=49)
    [a] = editais_nao_encontrados([AmostraEdital("s1", pub, False)], AGORA)
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "edital_nao_encontrado",
        "alta",
        None,
        "s1",
    )
    assert editais_nao_encontrados([AmostraEdital("s1", pub, True)], AGORA) == []
    # no limite (exatamente 48 h) ainda não acusa; horas é parâmetro
    limite = AGORA - timedelta(hours=48)
    assert editais_nao_encontrados([AmostraEdital("s2", limite, False)], AGORA) == []
    assert len(editais_nao_encontrados([AmostraEdital("s2", limite, False)], AGORA, horas=47)) == 1


def _ed(id: str, fonte: str, ext: str, orgao: str = "O", num: str = "1", obj: str = "X",  # noqa: PLR0913, PLR0917
        vinc: str | None = None) -> EditalRef:  # fmt: skip
    return EditalRef(id, fonte, ext, orgao, num, obj, vinc)


def test_duplicado_por_fonte_e_id_externo_normalizado() -> None:
    eds = [
        _ed("9", "pncp", " AB 12 ", "o1"),
        _ed("3", "pncp", "ab12", "o2"),
        _ed("5", "pncp", "zz"),
    ]
    [a] = editais_duplicados(eds)
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "edital_duplicado",
        "media",
        None,
        "3",
    )
    assert sorted(a.detalhe["ids"]) == ["3", "9"]


def test_duplicado_por_orgao_numero_objeto_em_fontes_diferentes() -> None:
    eds = [_ed("1", "pncp", "a", " Prefeitura X ", "10/2026", "Compra  de CADEIRAS"),
           _ed("2", "bll", "b", "prefeitura x", "10/2026", "compra de cadeiras")]  # fmt: skip
    [a] = editais_duplicados(eds)
    assert a.registro_id == "1" and sorted(a.detalhe["ids"]) == ["1", "2"]


def test_duplicado_nao_acusa_limpo_vinculado_ou_mesma_fonte() -> None:
    assert editais_duplicados([_ed("1", "pncp", "a", num="1"), _ed("2", "bll", "b", num="2")]) == []
    # vinculados entre si: não é duplicata
    assert editais_duplicados([_ed("1", "pncp", "a"), _ed("2", "bll", "b", vinc="1")]) == []
    # mesmo órgão+número+objeto na MESMA fonte com ids distintos: regra só vale entre fontes
    assert editais_duplicados([_ed("1", "pncp", "a"), _ed("2", "pncp", "b")]) == []


def _fonte(ativa: bool = True, ok: bool | None = True, exec_: datetime | None = AGORA,
           iv: timedelta = timedelta(hours=1),
           criada_em: datetime = AGORA - timedelta(days=30)) -> Fonte:  # fmt: skip
    return Fonte("f1", "pncp", ativa, ok, exec_, iv, criada_em)


def test_fontes_com_erro() -> None:
    [a] = fontes_com_erro([_fonte(ok=False)], AGORA)
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "fonte_com_erro",
        "alta",
        None,
        "f1",
    )
    assert len(fontes_com_erro([_fonte(exec_=AGORA - timedelta(hours=3))], AGORA)) == 1
    assert fontes_com_erro([_fonte()], AGORA) == []
    assert fontes_com_erro([_fonte(ok=None)], AGORA) == []  # nunca checada: não acusa por isso


def test_fontes_limite_de_dois_intervalos_e_inativa() -> None:
    assert fontes_com_erro([_fonte(exec_=AGORA - timedelta(hours=2))], AGORA) == []
    assert fontes_com_erro([_fonte(ativa=False, ok=False, exec_=None)], AGORA) == []


def test_produtos_classificacao_suspeita() -> None:
    p = Produto("p1", A, "limpeza", ["papelaria", "papelaria", "limpeza"])
    [a] = produtos_classificacao_suspeita([p])
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "produto_classificacao_suspeita",
        "baixa",
        A,
        "p1",
    )
    assert (
        produtos_classificacao_suspeita([Produto("p1", A, "papelaria", p.categorias_dos_itens)])
        == []
    )
    # limiar: 3 itens acusa, 2 não
    assert len(produtos_classificacao_suspeita([Produto("p", B, "x", ["y", "y", "y"])])) == 1
    assert produtos_classificacao_suspeita([Produto("p", B, "x", ["y", "y"])]) == []


def test_fichas_desatualizadas_motivos() -> None:
    ok = Ficha("ok", A, date(2027, 1, 1), "vigente", date(2026, 1, 1))
    venc = Ficha("v", A, date(2026, 12, 6), "vigente", date(2026, 1, 1))
    sit = Ficha("s", B, date(2027, 1, 1), "cancelada", date(2026, 1, 1))
    velha = Ficha("e", B, None, "vigente", date(2024, 12, 6))
    res = {a.registro_id: a for a in fichas_desatualizadas([ok, venc, sit, velha], HOJE)}
    assert set(res) == {"v", "s", "e"}
    assert all(a.codigo == "ficha_desatualizada" and a.gravidade == "media" for a in res.values())
    assert (res["v"].empresa_id, res["s"].empresa_id) == (A, B)
    assert len({str(a.detalhe["motivo"]) for a in res.values()}) == 3


def test_fichas_limites() -> None:
    # valida_ate == hoje e emissão há exatamente 24 meses ainda não acusam
    assert fichas_desatualizadas([Ficha("a", A, HOJE, "vigente", date(2024, 12, 7))], HOJE) == []
    # sem datas e vigente: limpo
    assert fichas_desatualizadas([Ficha("b", A, None, "vigente", None)], HOJE) == []
    # meses_max é parâmetro
    f = Ficha("c", A, None, "vigente", date(2026, 1, 1))
    assert len(fichas_desatualizadas([f], HOJE, meses_max=6)) == 1


def test_documentos_pendentes() -> None:
    [a] = documentos_pendentes([Pendencia(A, "e1", 2, 1), Pendencia(B, "e2", 0, 0)])
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "documento_pendente",
        "alta",
        A,
        "e1",
    )
    assert a.tabela == "priv.acompanhamentos"  # a tela abre o acompanhamento na aba Documentos
    assert (a.detalhe["ausentes"], a.detalhe["vencidos"]) == (2, 1)
    # limiar: total 1 já acusa
    assert len(documentos_pendentes([Pendencia(A, "e1", 0, 1)])) == 1
    assert len(documentos_pendentes([Pendencia(A, "e1", 1, 0), Pendencia(A, "e2", 1, 0)])) == 2


def test_alertas_nao_enviados() -> None:
    dev = AGORA - timedelta(hours=2, minutes=1)
    [a] = alertas_nao_enviados([Alerta("ev1", A, dev, False, "D-3")], AGORA)
    assert (a.codigo, a.gravidade, a.empresa_id, a.tabela, a.registro_id) == (
        "alerta_nao_enviado",
        "alta",
        A,
        "priv.agenda_eventos",
        "ev1",
    )
    assert a.detalhe == {"marco": "D-3"}
    assert alertas_nao_enviados([Alerta("ev1", A, dev, True, "D-3")], AGORA) == []
    # exatamente na tolerância não acusa; tolerância é parâmetro
    lim = AGORA - timedelta(hours=2)
    assert alertas_nao_enviados([Alerta("ev2", A, lim, False, "D0")], AGORA) == []
    assert (
        len(alertas_nao_enviados([Alerta("ev2", A, lim, False, "D0")], AGORA, timedelta(hours=1)))
        == 1
    )


def test_prazos_divergentes() -> None:
    [a] = prazos_divergentes([Prazo("p1", A, date(2026, 12, 10), date(2026, 12, 11)),
                              Prazo("p2", B, date(2026, 12, 10), date(2026, 12, 10))])  # fmt: skip
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "prazo_divergente",
        "alta",
        A,
        "p1",
    )
    assert "2026-12-10" in a.detalhe.values() and "2026-12-11" in a.detalhe.values()


def test_jobs_falhando() -> None:
    [a] = jobs_falhando([ContagemJob("coletar", 3), ContagemJob("email", 2)])
    assert (a.codigo, a.gravidade, a.empresa_id, a.registro_id) == (
        "job_falhando",
        "media",
        None,
        "coletar",
    )
    assert a.detalhe["falhas_24h"] == 3
    assert len(jobs_falhando([ContagemJob("email", 2)], minimo=2)) == 1
    assert jobs_falhando([ContagemJob("email", 0)]) == []


def test_detalhe_sem_texto_livre() -> None:
    achados = [
        *editais_duplicados(
            [_ed("1", "pncp", "a", obj="segredo"), _ed("2", "pncp", " A ", obj="s")]
        ),
        *produtos_classificacao_suspeita([Produto("p", A, "x", ["y", "y", "y"])]),
        *fichas_desatualizadas([Ficha("f", A, date(2020, 1, 1), "vigente", None)], HOJE),
        *documentos_pendentes([Pendencia(A, "e", 1, 1)]),
        *prazos_divergentes([Prazo("p", A, date(2026, 1, 1), date(2026, 1, 2))]),
        *jobs_falhando([ContagemJob("t", 9)]),
    ]
    assert achados
    for a in achados:
        assert not PROIBIDAS & set(a.detalhe)
        assert all(isinstance(v, (str, int, list, type(None))) for v in a.detalhe.values())


def test_produto_empate_nao_acusa() -> None:
    assert produtos_classificacao_suspeita([Produto("p", A, "B", ["A", "A", "B", "B"])]) == []
    [a] = produtos_classificacao_suspeita([Produto("p", A, "C", ["B", "A", "B", "A"])])
    assert a.detalhe["categoria_comum"] == "A"


def test_fonte_sem_execucao() -> None:
    nova = _fonte(exec_=None, criada_em=AGORA - timedelta(hours=1))
    assert fontes_com_erro([nova], AGORA) == []
    antiga = _fonte(exec_=None, criada_em=AGORA - timedelta(hours=3))
    assert len(fontes_com_erro([antiga], AGORA)) == 1


def test_duplicado_chave_vazia_nao_acusa() -> None:
    assert editais_duplicados([_ed("1", "pncp", " "), _ed("2", "pncp", "")]) == []
    assert editais_duplicados([_ed("1", "pncp", "a", obj=""), _ed("2", "bll", "b", obj="")]) == []


def test_duplicado_vinculo_parcial_e_componentes() -> None:
    # 2 vinculado a 1; 3 é outro edital igual em outra fonte: acusa 1 e 3 (e 2 entra no grupo)
    eds = [_ed("1", "pncp", "a"), _ed("2", "bll", "b", vinc="1"), _ed("3", "dom", "c")]
    [a] = editais_duplicados(eds)
    assert sorted(a.detalhe["ids"]) == ["1", "2", "3"]
    # grupos sobrepostos viram um só achado: 1~2 por id externo, 2~3 por conteúdo
    eds = [_ed("1", "pncp", "a", "o1"), _ed("2", "pncp", "a", "o2", "5", "z"),
           _ed("3", "bll", "q", "o2", "5", "z")]  # fmt: skip
    [a] = editais_duplicados(eds)
    assert a.detalhe["ids"] == ["1", "2", "3"]


def test_documento_pendente_aponta_o_acompanhamento() -> None:
    [a] = documentos_pendentes([Pendencia(A, "ac1", 1, 0)])
    assert (a.tabela, a.registro_id) == ("priv.acompanhamentos", "ac1")
