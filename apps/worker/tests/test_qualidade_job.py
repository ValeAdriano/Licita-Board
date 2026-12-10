"""Job de auditoria de qualidade com banco (VV_ADMIN_URL_TEST): CA-2 (prazo_divergente) e CA-4 (rodada repetida não duplica)."""

import os
import uuid
from datetime import UTC, datetime, timedelta
from typing import Any

import psycopg
import pytest

from tests.test_coleta import _admin, _n
from worker.agenda import calcular_acompanhamento
from worker.qualidade import ALLOWLIST, _gravar, auditar
from worker.rules.qualidade import Achado

pytestmark = pytest.mark.skipif(
    not os.environ.get("VV_ADMIN_URL_TEST"), reason="sem banco de teste"
)
AGORA = datetime(2026, 11, 5, 12, 0, tzinfo=UTC)
FERIADO = "2026-12-11"  # 3º dia útil antes da abertura de 16/12: feriado novo empurra o limite


@pytest.fixture
def cena() -> Any:
    assert _admin("select current_database()")[0][0] != "vv"
    emp = str(uuid.uuid4())
    _admin(
        "insert into core.empresas (id, razao_social, cnpj) values (%s, 'Qualidade Teste', '49012345000154')",
        emp,
    )
    fonte = _admin("select id from ops.fontes where slug = 'pncp'")[0][0]
    org = _admin(
        "insert into pub.orgaos (cnpj, razao_social, uf, codigo_ibge) values (%s, 'Órgão', 'PR', '4106902') returning id",
        f"{uuid.uuid4().int % 10**14:014d}",
    )[0][0]
    ed = _admin(
        "insert into pub.editais (fonte_id, id_externo, orgao_id, objeto, hash_conteudo) values (%s, %s, %s, 'x', repeat('a', 64)) returning id",
        fonte,
        f"QL-{uuid.uuid4()}",
        org,
    )[0][0]
    ac = _admin(
        "insert into priv.acompanhamentos (empresa_id, edital_id, data_abertura, abertura_confirmada) values (%s, %s, %s, true) returning id",
        emp,
        ed,
        datetime(2026, 12, 16, 10, 0, tzinfo=UTC),
    )[0][0]
    conn = psycopg.connect(os.environ["VV_ADMIN_URL_TEST"])
    conn.execute("set role vv_worker")
    conn.commit()
    yield conn, emp, str(ac)
    conn.close()
    _admin("delete from ops.qualidade_achados")
    _admin("delete from ops.qualidade_rodadas")
    _admin("delete from pub.feriados where data = %s", FERIADO)
    _admin("alter table priv.agenda_evento_historico disable trigger agenda_historico_imutavel")
    _admin("delete from priv.agenda_evento_historico")
    _admin("delete from priv.agenda_eventos")
    _admin("delete from priv.acompanhamentos")
    _admin("alter table priv.agenda_evento_historico enable trigger agenda_historico_imutavel")
    _admin("alter table core.empresas disable trigger user")
    _admin("delete from core.empresas where id = %s", emp)
    _admin("alter table core.empresas enable trigger user")


def _abertos(emp: str, codigo: str) -> int:
    return _n(
        f"select count(*) from ops.qualidade_achados where empresa_id = '{emp}' and codigo = '{codigo}' and resolvido_em is null"
    )


def test_prazo_calculado_e_depois_feriado_novo_gera_achado_ca2(cena: Any) -> None:
    conn, emp, ac = cena
    assert calcular_acompanhamento(conn, ac, AGORA) > 0
    auditar(conn, AGORA)
    assert _abertos(emp, "prazo_divergente") == 0  # caso limpo: nada acusado
    _admin(
        "insert into pub.feriados (data, nome, tipo, abrangencia, origem) values (%s, 'Feriado novo', 'feriado', 'nacional', 'manual')",
        FERIADO,
    )
    auditar(conn, AGORA)
    assert _abertos(emp, "prazo_divergente") >= 1
    detalhe = _admin(
        "select detalhe from ops.qualidade_achados where empresa_id = %s and codigo = 'prazo_divergente'",
        emp,
    )[0][0]
    assert set(detalhe) == ALLOWLIST["prazo_divergente"]  # só datas, nada de texto livre


def test_rodada_repetida_nao_duplica_achado_aberto_ca4(cena: Any) -> None:
    conn, emp, ac = cena
    calcular_acompanhamento(conn, ac, AGORA)
    _admin(
        "insert into pub.feriados (data, nome, tipo, abrangencia, origem) values (%s, 'Feriado novo', 'feriado', 'nacional', 'manual')",
        FERIADO,
    )
    auditar(conn, AGORA)
    n = _abertos(emp, "prazo_divergente")
    assert n >= 1
    auditar(conn, AGORA)
    assert _abertos(emp, "prazo_divergente") == n
    assert _n(f"select count(*) from ops.qualidade_achados where empresa_id = '{emp}'") == n
    # a causa some (feriado removido): o achado se resolve sozinho, sem resolvido_por
    _admin("delete from pub.feriados where data = %s", FERIADO)
    auditar(conn, AGORA)
    assert _abertos(emp, "prazo_divergente") == 0
    assert _n("select count(*) from ops.qualidade_achados where resolvido_por is not null") == 0


def test_detalhe_fora_da_allowlist_nao_e_gravado(cena: Any) -> None:
    conn, emp, _ = cena
    rodada = conn.execute(
        "insert into ops.qualidade_rodadas (versao_regras) values ('t') returning id"
    ).fetchone()
    assert rodada is not None
    _gravar(
        conn,
        rodada[0],
        Achado(
            "ficha_desatualizada",
            "media",
            emp,
            "priv.fichas_tecnicas",
            "x1",
            {"motivo": "vencida", "nome": "Fulano"},
        ),
    )
    conn.commit()
    d = _admin("select detalhe from ops.qualidade_achados where registro_id = 'x1'")[0][0]
    assert d == {"motivo": "vencida"}


def test_checklist_com_ausente_e_vencido_gera_documento_pendente(cena: Any) -> None:
    conn, emp, ac = cena
    tipos = [r[0] for r in _admin("select id from pub.tipos_documento order by slug limit 3")]
    for tipo, situacao in zip(tipos, ["ausente", "vencido", "valido"], strict=True):
        ex = _admin(
            "insert into priv.checklist_exigencias (empresa_id, acompanhamento_id, tipo_id) values (%s, %s, %s) returning id",
            emp,
            ac,
            tipo,
        )[0][0]
        _admin(
            "insert into priv.checklist_resultados (empresa_id, exigencia_id, situacao, data_referencia) values (%s, %s, %s, current_date)",
            emp,
            ex,
            situacao,
        )
    auditar(conn, AGORA)
    [(tabela, registro, detalhe)] = _admin(
        "select tabela, registro_id, detalhe from ops.qualidade_achados where empresa_id = %s and codigo = 'documento_pendente'",
        emp,
    )
    assert (tabela, registro, detalhe) == (
        "priv.acompanhamentos",
        ac,
        {"ausentes": 1, "vencidos": 1},
    )
    # tudo válido de novo: o achado se resolve sozinho
    _admin("update priv.checklist_resultados set situacao = 'valido' where empresa_id = %s", emp)
    auditar(conn, AGORA)
    assert _abertos(emp, "documento_pendente") == 0


def test_marco_de_alerta_sem_registro_de_envio_gera_achado(cena: Any) -> None:
    conn, emp, ac = cena
    # prazo a 3 dias (D-3), criado bem antes: o marco já devia ter saído
    ev = _admin(
        "insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, status, data_limite_legal, created_at, updated_at) "
        "values (%s, %s, 'impugnacao', 'sugerido', %s, %s, %s) returning id",
        emp,
        ac,
        AGORA + timedelta(days=3),
        AGORA - timedelta(days=10),
        AGORA - timedelta(days=10),
    )[0][0]
    auditar(conn, AGORA)
    [(tabela, registro, detalhe)] = _admin(
        "select tabela, registro_id, detalhe from ops.qualidade_achados where empresa_id = %s and codigo = 'alerta_nao_enviado'",
        emp,
    )
    assert (tabela, registro, detalhe) == ("priv.agenda_eventos", str(ev), {"marco": "D-3"})
    # o alerta sai (para qualquer pessoa): o achado se resolve sozinho
    usuario = _admin(
        "insert into core.usuarios (email, nome) values (%s, 'Teste') returning id",
        f"q-{uuid.uuid4()}@exemplo.com.br",
    )[0][0]
    _admin(
        "insert into priv.agenda_alertas (empresa_id, evento_id, usuario_id, marco) values (%s, %s, %s, 'D-3')",
        emp,
        ev,
        usuario,
    )
    auditar(conn, AGORA)
    assert _abertos(emp, "alerta_nao_enviado") == 0
    _admin("delete from priv.agenda_alertas where usuario_id = %s", usuario)
    _admin("delete from core.usuarios where id = %s", usuario)


def test_evento_alterado_ha_pouco_ainda_nao_acusa(cena: Any) -> None:
    conn, emp, ac = cena
    _admin(
        "insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, status, data_limite_legal, created_at, updated_at) "
        "values (%s, %s, 'impugnacao', 'sugerido', %s, %s, %s)",
        emp,
        ac,
        AGORA + timedelta(days=1),
        AGORA - timedelta(days=10),
        AGORA - timedelta(hours=1),
    )
    auditar(conn, AGORA)
    assert _abertos(emp, "alerta_nao_enviado") == 0


def test_marco_atingido_ontem_conta_desde_ontem(cena: Any) -> None:
    conn, emp, ac = cena
    # a 4 dias o marco vigente é D-5, atingido ontem: já devia ter saído
    _admin(
        "insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, status, data_limite_legal, created_at, updated_at) "
        "values (%s, %s, 'impugnacao', 'sugerido', %s, %s, %s)",
        emp,
        ac,
        AGORA + timedelta(days=4),
        AGORA - timedelta(days=10),
        AGORA - timedelta(days=10),
    )
    auditar(conn, AGORA)
    [(detalhe,)] = _admin(
        "select detalhe from ops.qualidade_achados where empresa_id = %s and codigo = 'alerta_nao_enviado'",
        emp,
    )
    assert detalhe == {"marco": "D-5"}
