-- Fase 13 · 13.3-a (Q-52): estrutura e grants da assinatura de calendário; o comportamento (A x B, feed) está em isolamento/priv_calendario_assinaturas.
begin;
set local search_path = tap;
select plan(8);

select ok((select relrowsecurity from pg_class where oid = 'priv.calendario_assinaturas'::regclass), 'RLS ligada');
select ok(not has_column_privilege('vv_api', 'priv.calendario_assinaturas', 'token_hash', 'select'), 'a API não lê o hash do token');
select ok(has_column_privilege('vv_api', 'priv.calendario_assinaturas', 'revogado_em', 'select'), 'a API lê o estado (por coluna)');
select ok(not has_table_privilege('vv_api', 'priv.calendario_assinaturas', 'insert, update, delete'), 'a API só escreve pelas funções');
select ok(not has_table_privilege('vv_worker', 'priv.calendario_assinaturas', 'select, insert, update, delete'), 'o worker não toca a tabela');
select ok(has_function_privilege('vv_api', 'priv.feed_calendario(bytea)', 'execute')
  and has_function_privilege('vv_api', 'priv.criar_assinatura_calendario(uuid, bytea, uuid)', 'execute')
  and has_function_privilege('vv_api', 'priv.revogar_assinatura_calendario(uuid)', 'execute'), 'a API executa as três funções');
select ok(not has_function_privilege('public', 'priv.feed_calendario(bytea)', 'execute'), 'PUBLIC não executa o feed');
select throws_ok($$ insert into priv.calendario_assinaturas (empresa_id, usuario_id, token_hash) values (gen_random_uuid(), gen_random_uuid(), '\x01') $$,
  '23514', null, 'o hash tem de ter 32 bytes');

select * from finish();
rollback;
