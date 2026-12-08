-- Isolamento A x B de priv.calendario_assinaturas e casos do feed (spec fase-13 §5.1): A x B nas funções e na RLS; o feed só traz a empresa do token e só
-- os campos mínimos; revogada, vínculo/usuário inativo, sem permissão, 90 dias sem uso = null; reativar não ressuscita; superadmin sem vínculo não assina.
begin;
set local search_path = tap;
select plan(33);

select tests.criar_empresas_ab();
select tests.cena_analise();
select tests.criar_usuario('u_vinc'); select tests.criar_usuario('u_user'); select tests.criar_usuario('u_perm'); select tests.criar_usuario('u_semperm');
select tests.criar_usuario('u_velho'); select tests.criar_usuario('super_c', true);
select tests.vincular('u_vinc', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.vincular('u_user', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.vincular('u_perm', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.vincular('u_semperm', 'A', 'OPERADOR', array['editais:visualizar']);
select tests.vincular('u_velho', 'A', 'OPERADOR', array['agenda:visualizar']);

-- Eventos: A tem 1 válido, 1 dispensado, 1 antigo (fora da janela) e 1 distante (fora); B tem 1 válido.
insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, data_limite_legal, status)
select ac.empresa_id, ac.id, 'esclarecimento', now() + interval '10 days', 'sugerido' from priv.acompanhamentos ac;
insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, data_limite_legal, status)
select ac.empresa_id, ac.id, t.tipo, now() + t.dias * interval '1 day', t.status
  from priv.acompanhamentos ac, (values ('impugnacao', 10, 'dispensado'), ('razoes_recurso', -40, 'sugerido'), ('disputa', 200, 'sugerido')) t(tipo, dias, status)
 where ac.empresa_id = tests.empresa_id('A');

-- Assinaturas diretas (como superusuário) para os casos de perda de acesso.
insert into priv.calendario_assinaturas (empresa_id, usuario_id, token_hash) values
  (tests.empresa_id('A'), tests.usuario_id('u_vinc'), sha256('tok-vinc'::bytea)),
  (tests.empresa_id('A'), tests.usuario_id('u_user'), sha256('tok-user'::bytea)),
  (tests.empresa_id('A'), tests.usuario_id('u_perm'), sha256('tok-perm'::bytea)),
  (tests.empresa_id('A'), tests.usuario_id('u_semperm'), sha256('tok-semperm'::bytea));
insert into priv.calendario_assinaturas (empresa_id, usuario_id, token_hash, ultimo_uso_em, created_at)
values (tests.empresa_id('A'), tests.usuario_id('u_velho'), sha256('tok-velho'::bytea), now() - interval '91 days', now() - interval '200 days');

-- Sessões e tokens de step-up (uma verificação MFA = um token: mfa_em distintos).
select tests.autenticar_como('usuario_a'); select tests.sair();
select tests.autenticar_como('usuario_b'); select tests.sair();
select tests.autenticar_como('super_c'); select tests.sair();
insert into core.step_up_tokens (usuario_id, escopo, sessao_id, mfa_em, expira_em) values
  (tests.usuario_id('usuario_a'), 'calendario_assinatura', tests.sessao_id('usuario_a'), now(), now() + interval '5 minutes'),
  (tests.usuario_id('usuario_a'), 'calendario_assinatura', tests.sessao_id('usuario_a'), now() - interval '1 second', now() + interval '5 minutes'),
  (tests.usuario_id('usuario_a'), 'aprovar_peca', tests.sessao_id('usuario_a'), now() - interval '2 seconds', now() + interval '5 minutes'),
  (tests.usuario_id('usuario_b'), 'calendario_assinatura', tests.sessao_id('usuario_b'), now(), now() + interval '5 minutes'),
  (tests.usuario_id('usuario_b'), 'calendario_assinatura', tests.sessao_id('usuario_b'), now() - interval '1 second', now() + interval '5 minutes'),
  (tests.usuario_id('super_c'), 'calendario_assinatura', tests.sessao_id('super_c'), now(), now() + interval '5 minutes');
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'a1', id from core.step_up_tokens where usuario_id = tests.usuario_id('usuario_a') and escopo = 'calendario_assinatura' order by mfa_em limit 1;
insert into g select 'a2', id from core.step_up_tokens where usuario_id = tests.usuario_id('usuario_a') and escopo = 'calendario_assinatura' order by mfa_em desc limit 1;
insert into g select 'a_outro', id from core.step_up_tokens where escopo = 'aprovar_peca';
insert into g select 'b1', id from core.step_up_tokens where usuario_id = tests.usuario_id('usuario_b') and escopo = 'calendario_assinatura' order by mfa_em limit 1;
insert into g select 'b2', id from core.step_up_tokens where usuario_id = tests.usuario_id('usuario_b') and escopo = 'calendario_assinatura' order by mfa_em desc limit 1;
insert into g select 'super', id from core.step_up_tokens where usuario_id = tests.usuario_id('super_c');

-- Criar: step-up obrigatório, do escopo certo, uso único; rotacionar revoga a anterior.
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-a1'::bytea), null) $$, '42501', null, 'sem step-up não cria');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-a1'::bytea), (select id from g where nome = 'a_outro')) $$, '42501', null, 'step-up de outro escopo não cria');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), '\x0102', (select id from g where nome = 'a1')) $$, '22023', null, 'hash de tamanho errado → 400');
select lives_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-a1'::bytea), (select id from g where nome = 'a1')) $$, 'A cria a assinatura com step-up');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-a-x'::bytea), (select id from g where nome = 'a1')) $$, '42501', null, 'o step-up é de uso único');
select lives_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-a2'::bytea), (select id from g where nome = 'a2')) $$, 'rotacionar cria outra');
select is((select count(*)::int from priv.calendario_assinaturas where revogado_em is null), 1, 'A vê só a própria assinatura ativa (a u_vinc etc. são de outras pessoas)');
select ok(tests.leitura($$ select 1 from priv.calendario_assinaturas where empresa_id = tests.empresa_id('B') $$) <= 0, 'A não lê linhas de B');
select tests.sair();

select is((select revogado_em is not null from priv.calendario_assinaturas where token_hash = sha256('tok-a1'::bytea)), true, 'a rotação revogou a anterior');
select is(priv.feed_calendario(sha256('tok-a1'::bytea)), null::jsonb, 'o token antigo vira vazio');

-- A x B: B não cria em A, não vê/edita/apaga/insere, não revoga a de A.
select tests.autenticar_como('usuario_b');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-b-em-a'::bytea), (select id from g where nome = 'b1')) $$, 'P0002', null, 'B não cria assinatura em A');
select is((select count(*)::int from priv.calendario_assinaturas where empresa_id = tests.empresa_id('A')), 0, 'B não vê as de A');
select ok(tests.dml_bloqueado($$ update priv.calendario_assinaturas set revogado_em = null where empresa_id = tests.empresa_id('A') $$), 'B não edita as de A');
select ok(tests.dml_bloqueado($$ delete from priv.calendario_assinaturas where empresa_id = tests.empresa_id('A') $$), 'B não apaga as de A');
select ok(tests.dml_bloqueado($$ insert into priv.calendario_assinaturas (empresa_id, usuario_id, token_hash) values (tests.empresa_id('A'), tests.usuario_id('usuario_b'), sha256('x'::bytea)) $$), 'B não insere em A');
select is(priv.revogar_assinatura_calendario(tests.empresa_id('A')), false, 'B não revoga a de A (nada seu)');
select lives_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('B'), sha256('tok-b1'::bytea), (select id from g where nome = 'b2')) $$, 'B cria a sua em B');
select tests.sair();

-- Feed: só a empresa do token, só os campos mínimos, janela e dispensado.
select is(jsonb_array_length(priv.feed_calendario(sha256('tok-a2'::bytea))), 1, 'feed de A: só o evento válido da janela (sem dispensado, antigo, distante)');
select is((select array_agg(k order by k) from jsonb_object_keys(priv.feed_calendario(sha256('tok-a2'::bytea)) -> 0) k),
  array['acompanhamento_id', 'data_limite_legal', 'evento_id', 'provisorio', 'status', 'tipo', 'updated_at'], 'só os campos não sensíveis');
select is((priv.feed_calendario(sha256('tok-a2'::bytea)) -> 0 ->> 'acompanhamento_id')::uuid, (select id from priv.acompanhamentos where empresa_id = tests.empresa_id('A')), 'o evento é de A');
select is((priv.feed_calendario(sha256('tok-b1'::bytea)) -> 0 ->> 'acompanhamento_id')::uuid, (select id from priv.acompanhamentos where empresa_id = tests.empresa_id('B')), 'o feed de B traz só B');
select is(priv.feed_calendario(sha256('nao-existe'::bytea)), null::jsonb, 'token desconhecido → vazio');
select is(priv.feed_calendario(null), null::jsonb, 'hash nulo → vazio');

-- Perda de acesso: vínculo, usuário, permissão, 90 dias; reativar não ressuscita; sem vínculo (superadmin) não assina.
update core.vinculos set ativo = false where usuario_id = tests.usuario_id('u_vinc');
select is(priv.feed_calendario(sha256('tok-vinc'::bytea)), null::jsonb, 'vínculo inativo → vazio');
update core.vinculos set ativo = true where usuario_id = tests.usuario_id('u_vinc');
select is(priv.feed_calendario(sha256('tok-vinc'::bytea)), null::jsonb, 'reativar o vínculo não ressuscita o token');
update core.usuarios set ativo = false where id = tests.usuario_id('u_user');
update core.usuarios set ativo = true where id = tests.usuario_id('u_user');
select is(priv.feed_calendario(sha256('tok-user'::bytea)), null::jsonb, 'usuário desativado e reativado: o token continua revogado');
delete from core.permissoes where modulo = 'agenda' and vinculo_id = (select id from core.vinculos where usuario_id = tests.usuario_id('u_perm'));
select is(priv.feed_calendario(sha256('tok-perm'::bytea)), null::jsonb, 'sem agenda/visualizar → vazio');
select is(priv.feed_calendario(sha256('tok-semperm'::bytea)), null::jsonb, 'vínculo sem a permissão → vazio');
select is(priv.feed_calendario(sha256('tok-velho'::bytea)), null::jsonb, '90 dias sem uso → vazio');
select isnt((select revogado_em from priv.calendario_assinaturas where token_hash = sha256('tok-velho'::bytea)), null, 'e fica revogada');

select tests.autenticar_como('super_c');
select throws_ok($$ select priv.criar_assinatura_calendario(tests.empresa_id('A'), sha256('tok-super'::bytea), (select id from g where nome = 'super')) $$, 'P0002', null, 'superadmin sem vínculo não assina');
select tests.sair();

-- ultimo_uso_em: gravado no máximo 1x/hora; e a trilha não leva o hash.
update priv.calendario_assinaturas set ultimo_uso_em = now() - interval '10 minutes' where token_hash = sha256('tok-a2'::bytea);
select priv.feed_calendario(sha256('tok-a2'::bytea));
select ok((select ultimo_uso_em < now() - interval '5 minutes' from priv.calendario_assinaturas where token_hash = sha256('tok-a2'::bytea)), 'uso há menos de 1 h não regrava');
select ok(not exists (select 1 from audit.audit_log where table_name = 'calendario_assinaturas' and new_data::text like '%' || encode(sha256('tok-a2'::bytea), 'hex') || '%')
  and exists (select 1 from audit.audit_log where table_name = 'calendario_assinaturas' and operation = 'INSERT'), 'a trilha existe e redige o hash');

select * from finish();
rollback;
