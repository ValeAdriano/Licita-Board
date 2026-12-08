-- Fase 13 · 13.6: estrutura, grants, dedupe do achado aberto, resolver e retenção da auditoria de qualidade.
begin;
set local search_path = tap;
select plan(14);

select tests.criar_empresas_ab();
select tests.criar_usuario('super_q', true);
insert into ops.qualidade_rodadas (id, versao_regras) values ('00000000-0000-7000-8000-000000000001', 'teste');

-- dedupe (CA-4): o mesmo achado aberto não entra duas vezes, nem o de plataforma (empresa_id nulo)
insert into ops.qualidade_achados (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id)
values ('00000000-0000-7000-8000-000000000001', 'prazo_divergente', 'alta', tests.empresa_id('A'), 'priv.agenda_eventos', 'e1');
select throws_ok($$ insert into ops.qualidade_achados (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id)
  values ('00000000-0000-7000-8000-000000000001', 'prazo_divergente', 'alta', tests.empresa_id('A'), 'priv.agenda_eventos', 'e1') $$, '23505', null, 'achado aberto igual não duplica');
insert into ops.qualidade_achados (rodada_id, codigo, gravidade, tabela, registro_id)
values ('00000000-0000-7000-8000-000000000001', 'job_falhando', 'media', 'ops.jobs', 'email_alerta');
select throws_ok($$ insert into ops.qualidade_achados (rodada_id, codigo, gravidade, tabela, registro_id)
  values ('00000000-0000-7000-8000-000000000001', 'job_falhando', 'media', 'ops.jobs', 'email_alerta') $$, '23505', null, 'achado de plataforma aberto igual não duplica (nulls not distinct)');
select throws_ok($$ insert into ops.qualidade_achados (rodada_id, codigo, gravidade, tabela, registro_id, nota)
  values ('00000000-0000-7000-8000-000000000001', 'x_y_z', 'media', 'ops.jobs', 'k', repeat('a', 501)) $$, '23514', null, 'nota tem limite de tamanho');

-- grants: o worker não grava nota nem resolvido_por, e não apaga
select ok(not has_column_privilege('vv_worker', 'ops.qualidade_achados', 'nota', 'insert'), 'worker não insere nota');
select ok(not has_column_privilege('vv_worker', 'ops.qualidade_achados', 'resolvido_por', 'update'), 'worker não grava resolvido_por');
select ok(not has_table_privilege('vv_worker', 'ops.qualidade_achados', 'delete'), 'worker não apaga achado direto');
select ok(not has_table_privilege('vv_api', 'ops.qualidade_achados', 'insert, update, delete'), 'a API só lê a tabela');

-- resolver: relatorios/editar na empresa do achado
select tests.autenticar_como('usuario_a');
select lives_ok($$ select ops.resolver_achado_qualidade((select id from ops.qualidade_achados where registro_id = 'e1'), '  conferido  ') $$, 'admin da empresa resolve');
select is((select nota from ops.qualidade_achados where registro_id = 'e1'), 'conferido', 'a nota é gravada sem espaços');
select throws_ok($$ select ops.resolver_achado_qualidade((select id from ops.qualidade_achados where registro_id = 'e1')) $$, '22023', null, 'já resolvido → 400');
select tests.sair();

-- SUPERADMIN resolve achado de plataforma; achado resolvido não reabre
select tests.autenticar_como('super_q');
select lives_ok($$ select ops.resolver_achado_qualidade((select id from ops.qualidade_achados where registro_id = 'email_alerta')) $$, 'SUPERADMIN resolve achado de plataforma');
select tests.sair();
select throws_ok($$ update ops.qualidade_achados set resolvido_em = null where registro_id = 'email_alerta' $$, '22023', null, 'resolvido não reabre');

-- retenção: só o resolvido há mais de 180 dias vai embora, e a rodada guarda a contagem
update ops.qualidade_achados set resolvido_em = now() - interval '181 days' where registro_id = 'e1';
select is(ops.expurgar_achados_qualidade(180), 1, 'expurgo apaga o resolvido antigo');
select is((select expurgados from ops.qualidade_rodadas where id = '00000000-0000-7000-8000-000000000001'), 1, 'a rodada guarda a contagem');

select * from finish();
rollback;
