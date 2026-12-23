"""Modo sessão com banco (VV_ADMIN_URL_TEST): quem recebe, uma vez só, motivos só para quem pode ver, e-mail só sem push."""

import json
import os
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

import pytest

from tests.test_agenda_alertas import cena as cena  # noqa: PLC0414 - fixture reaproveitada
from tests.test_coleta import _admin, _n
from worker.email import mensagem_sessao
from worker.fila import GRUPOS, grupo_de
from worker.sessao import alertar, email_reserva, lembrar_aberturas

com_banco = pytest.mark.skipif(not os.environ.get("VV_ADMIN_URL_TEST"), reason="sem banco de teste")


def _permitir(emp: str, usuario: str, modulo: str, *acoes: str) -> None:
    for acao in acoes:
        _admin(
            "insert into core.permissoes (vinculo_id, empresa_id, modulo, acao) select id, empresa_id, %s, %s from core.vinculos where usuario_id = %s and empresa_id = %s",
            modulo, acao, usuario, emp,
        )  # fmt: skip


def _evento(emp: str, ac: str, tipo: str) -> str:
    return str(
        _admin(
            "insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo) values (%s, %s, %s) returning id",
            emp, ac, tipo,
        )[0][0]
    )  # fmt: skip


def _marco(
    emp: str, ac: str, autor: str | None, minutos: int | None = 20, substitui: str | None = None
) -> str:
    agora = datetime.now(UTC)
    return str(
        _admin(
            "insert into priv.sessao_marcos (empresa_id, acompanhamento_id, marco, ocorrido_em, duracao_min, prazo_fim, created_by, substitui_id) "
            "values (%s, %s, 'prazo_intencao_aberto', %s, %s, %s, %s, %s) returning id",
            emp, ac, agora, minutos, agora + timedelta(minutes=minutos) if minutos else None, autor, substitui,
        )[0][0]
    )  # fmt: skip


def _recebidas(tipo: str) -> dict[str, tuple[str, str]]:
    return {
        str(u): (corpo, link)
        for u, corpo, link in _admin(
            "select usuario_id, corpo, link from core.notificacoes where tipo = %s", tipo
        )
    }


def _emails() -> list[dict[str, str]]:
    return [
        p if isinstance(p, dict) else json.loads(p)
        for (p,) in _admin("select payload from ops.jobs where tipo = 'email_agenda'")
    ]


@com_banco
def test_prazo_aberto_avisa_juridico_e_autor_uma_vez(cena: Any) -> None:
    conn, emp, ac, u = cena
    _permitir(emp, u["gestor"], "juridico", "visualizar", "elaborar_peca")
    _permitir(emp, u["cliente"], "juridico", "visualizar")
    _evento(emp, ac, "intencao_recurso")
    marco = _marco(emp, ac, u["operador"])
    assert alertar(conn, {"marco_id": marco}, emp) == 2
    r = _recebidas("sessao_intencao")
    assert set(r) == {u["gestor"], u["operador"]}
    assert r[u["gestor"]][1] == f"/agenda/acompanhamentos/{ac}/sessao"
    assert "Sem análise registrada" in r[u["gestor"]][0]  # vê o jurídico
    assert "análise" not in r[u["operador"]][0]  # não vê
    assert "até " in r[u["operador"]][0]
    assert {e["marco"] for e in _emails()} == {"sessao"} and len(_emails()) == 2
    assert alertar(conn, {"marco_id": marco}, emp) == 0  # reprocessar não repete
    assert _n("select count(*) from core.notificacoes where tipo = 'sessao_intencao'") == 2
    assert alertar(conn, {"marco_id": marco}, str(uuid.uuid4())) == 0  # empresa do job não confere


@com_banco
def test_marco_corrigido_antes_do_aviso_avisa_o_que_vale_uma_vez(cena: Any) -> None:
    conn, emp, ac, u = cena
    _evento(emp, ac, "intencao_recurso")
    velho = _marco(emp, ac, u["operador"])
    novo = _marco(emp, ac, u["operador"], None, velho)
    assert (
        alertar(conn, {"marco_id": velho}, emp) == 1
    )  # o job era do marco antigo; a correção não criou outro
    assert "manifeste agora" in _recebidas("sessao_intencao")[u["operador"]][0]
    assert alertar(conn, {"marco_id": novo}, emp) == 0


@com_banco
def test_prazo_ja_decidido_ou_resultado_corrigido_nao_avisa(cena: Any) -> None:
    conn, emp, ac, u = cena
    _evento(emp, ac, "intencao_recurso")
    marco = _marco(emp, ac, u["operador"])
    _admin(
        "insert into priv.sessao_marcos (empresa_id, acompanhamento_id, marco, prazo_id) values (%s, %s, 'intencao_dispensada', %s)",
        emp, ac, marco,
    )  # fmt: skip
    assert alertar(conn, {"marco_id": marco}, emp) == 0


@com_banco
def test_quem_tem_push_nao_recebe_email(cena: Any) -> None:
    conn, emp, ac, u = cena
    _evento(emp, ac, "intencao_recurso")
    _admin(
        "insert into core.dispositivos_push (usuario_id, endpoint, p256dh, auth) values (%s, %s, %s, %s)",
        u["operador"], f"https://fcm.googleapis.com/fcm/send/{uuid.uuid4().hex}", "B" * 87, "a" * 22,
    )  # fmt: skip
    try:
        assert alertar(conn, {"marco_id": _marco(emp, ac, u["operador"])}, emp) == 1
        assert _emails() == []
        assert _n("select count(*) from ops.jobs where tipo = 'push_notificacao'") >= 1
        # servidor sem push, ou push que não chegou a nenhum aparelho: vai por e-mail, uma vez
        assert alertar(conn, {"marco_id": _marco(emp, ac, u["operador"])}, emp, push=False) == 1
        assert [e["marco"] for e in _emails()] == ["sessao"]
        aviso = str(
            _admin(
                "select id from core.notificacoes where tipo = 'sessao_intencao' order by created_at limit 1"
            )[0][0]
        )
        email_reserva(conn, aviso)
        email_reserva(conn, aviso)
        assert [e["marco"] for e in _emails()] == ["sessao", "sessao"]
        assert {e["usuario_id"] for e in _emails()} == {u["operador"]}
    finally:
        _admin("delete from ops.jobs where tipo = 'push_notificacao'")
        _admin("delete from core.dispositivos_push where usuario_id = %s", u["operador"])


@com_banco
def test_lembrete_30_minutos_antes_uma_vez_por_data(cena: Any) -> None:
    conn, emp, ac, u = cena
    _evento(emp, ac, "disputa")
    abre = datetime(2026, 12, 16, 10, 0, tzinfo=UTC)  # a da cena
    assert lembrar_aberturas(conn, abre - timedelta(minutes=31)) == 0
    assert (
        lembrar_aberturas(conn, abre - timedelta(minutes=29)) == 0
    )  # sem responsável e ninguém edita
    _permitir(emp, u["operador"], "agenda", "editar")
    assert lembrar_aberturas(conn, abre - timedelta(minutes=29)) == 1  # sem responsável: quem edita
    assert lembrar_aberturas(conn, abre - timedelta(minutes=28)) == 0
    assert "07:00" in _recebidas("sessao_abertura")[u["operador"]][0]
    _admin(
        "update priv.acompanhamentos set data_abertura = %s, responsavel_id = %s, abertura_confirmada = false where id = %s",
        abre + timedelta(days=1), u["gestor"], ac,
    )  # fmt: skip
    assert (
        lembrar_aberturas(conn, abre + timedelta(days=1, minutes=-10)) == 1
    )  # nova data, agora com responsável
    assert "não confirmada" in _recebidas("sessao_abertura")[u["gestor"]][0]


def test_email_da_sessao_leva_ao_modo_sessao_e_nao_promete_manifestar() -> None:
    m = mensagem_sessao("a@exemplo.test", "Órgão X", "sessao", "abc", "https://app.exemplo/")
    assert "https://app.exemplo/agenda/acompanhamentos/abc/sessao" in m.texto
    assert "não manifesta nada no portal" in m.texto


def test_avisos_com_prazo_de_minutos_tem_consumidor_proprio() -> None:
    assert {grupo_de(t) for t in ("alerta_sessao", "push_notificacao", "email_agenda")} == {
        "urgentes"
    }
    assert grupo_de("minutar_peca") == "curtos"
    assert grupo_de("coletar_fonte") == "pesados"
    assert set(GRUPOS) == {"curtos", "urgentes", "pesados"}
