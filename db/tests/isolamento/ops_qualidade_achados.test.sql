-- Isolamento A x B de ops.qualidade_achados (Fase 13, CA-3): achado da empresa A invisível para B; achado de plataforma só para SUPERADMIN;
-- marcar resolvido em achado de outra empresa → no_data_found. A tabela é de `ops`, por isso o teste mora aqui mesmo assim (spec §3.2).
begin;
set local search_path = tap;
select plan(11);

select tests.criar_empresas_ab();
select tests.criar_usuario('super_q', true);
select tests.criar_usuario('so_ver_q');
select tests.vincular('so_ver_q', 'A', 'OPERADOR', array['relatorios:visualizar']);

insert into ops.qualidade_rodadas (id, versao_regras) values ('00000000-0000-7000-8000-000000000001', 'teste');
insert into ops.qualidade_achados (id, rodada_id, codigo, gravidade, empresa_id, tabela, registro_id) values
  ('00000000-0000-7000-8000-0000000000a1', '00000000-0000-7000-8000-000000000001', 'prazo_divergente', 'alta', tests.empresa_id('A'), 'priv.agenda_eventos', 'a'),
  ('00000000-0000-7000-8000-0000000000b1', '00000000-0000-7000-8000-000000000001', 'prazo_divergente', 'alta', tests.empresa_id('B'), 'priv.agenda_eventos', 'b'),
  ('00000000-0000-7000-8000-0000000000c1', '00000000-0000-7000-8000-000000000001', 'fonte_com_erro', 'alta', null, 'ops.fontes', 'f');

select tests.autenticar_como('usuario_a');
select ok(tests.leitura($$ select 1 from ops.qualidade_achados where empresa_id = tests.empresa_id('A') $$) > 0, 'A lê o achado da própria empresa');
select ok(tests.leitura($$ select 1 from ops.qualidade_achados where empresa_id = tests.empresa_id('B') $$) <= 0, 'A não lê achado de B');
select ok(tests.leitura($$ select 1 from ops.qualidade_achados where empresa_id is null $$) <= 0, 'ADMIN_EMPRESA não lê achado de plataforma');
select ok(tests.leitura($$ select 1 from ops.qualidade_rodadas $$) <= 0, 'ADMIN_EMPRESA não lê as rodadas');
select ok(tests.dml_bloqueado($$ update ops.qualidade_achados set nota = 'x' where empresa_id = tests.empresa_id('A') $$), 'a API não edita achado direto');
select ok(tests.dml_bloqueado($$ delete from ops.qualidade_achados where empresa_id = tests.empresa_id('B') $$), 'A não apaga achado de B');
select ok(tests.dml_bloqueado($$ insert into ops.qualidade_achados (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id) values ('00000000-0000-7000-8000-000000000001', 'prazo_divergente', 'alta', tests.empresa_id('B'), 'x', 'y') $$), 'A não insere achado em nome de B');
select throws_ok($$ select ops.resolver_achado_qualidade('00000000-0000-7000-8000-0000000000b1') $$, 'P0002', null, 'A não resolve achado de B (404)');
select throws_ok($$ select ops.resolver_achado_qualidade('00000000-0000-7000-8000-0000000000c1') $$, 'P0002', null, 'ADMIN_EMPRESA não resolve achado de plataforma (404)');
select tests.sair();

select tests.autenticar_como('so_ver_q');
select throws_ok($$ select ops.resolver_achado_qualidade('00000000-0000-7000-8000-0000000000a1') $$, 'P0002', null, 'quem só visualiza não resolve (relatorios/editar)');
select tests.sair();

select tests.autenticar_como('super_q');
select ok(tests.leitura($$ select 1 from ops.qualidade_achados where empresa_id is null $$) > 0, 'SUPERADMIN lê achado de plataforma');
select tests.sair();

select * from finish();
rollback;
