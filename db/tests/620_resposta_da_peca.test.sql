-- Q-65 · peça protocolada lança o prazo de resposta da Administração; a resposta registrada na peça conclui.
begin;
set local search_path = tap;
select plan(18);

select tests.criar_empresas_ab();
select tests.criar_usuario('redator');
select tests.vincular('redator', 'A', 'JURIDICO', array['juridico:visualizar', 'juridico:elaborar_peca']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
create function pg_temp.peca(p_nome text, p_tipo text) returns void language sql as $$
  with n as (insert into priv.pecas (empresa_id, acompanhamento_id, tipo, titulo, status, arquivo_chave, arquivo_sha256, gerado_em)
             values (tests.empresa_id('A'), (select id from g where nome = 'ac'), p_tipo, p_nome, 'final', 'pecas/x.docx', repeat('c', 64), now()) returning id)
  insert into g select p_nome, id from n;
$$;
select pg_temp.peca('esc', 'esclarecimento'), pg_temp.peca('imp', 'impugnacao'), pg_temp.peca('rec', 'recurso');
create function pg_temp.ev() returns priv.agenda_eventos language sql as $$
  select * from priv.agenda_eventos where acompanhamento_id = (select id from g where nome = 'ac') and tipo = 'resposta_administracao';
$$;
create function pg_temp.protocola(p text, q timestamptz) returns void language sql as $$
  select priv.protocolar_peca(tests.empresa_id('A'), (select id from g where nome = p), '2026/1', q, null);
$$;
create function pg_temp.responde(p text) returns void language sql as $$
  select priv.registrar_resultado_peca(tests.empresa_id('A'), (select id from g where nome = p), 'deferido', null, null);
$$;

select tests.autenticar_como('redator');
select lives_ok($$ select pg_temp.protocola('rec', '2026-11-02 10:00-03') $$, 'protocola o recurso');
select tests.sair();
select is((select count(*)::int from priv.agenda_eventos where tipo = 'resposta_administracao'), 0, 'recurso não gera este prazo (a regra é do art. 164)');

select tests.autenticar_como('redator');
select lives_ok($$ select pg_temp.protocola('esc', '2026-11-03 10:00-03') $$, 'quem só tem o módulo jurídico protocola');
select tests.sair();
select is((select (e).base_data from (select pg_temp.ev() e) x), '2026-11-03 10:00-03'::timestamptz, 'o protocolo é a base do prazo');
select is((select count(*)::int from ops.jobs where tipo = 'calcular_prazos' and payload->>'acompanhamento_id' = (select id::text from g where nome = 'ac') and chave_idempotencia like 'calc:%'), 1, 'o worker é chamado para calcular');

update priv.agenda_eventos set data_limite_legal = '2026-11-06 23:59-03' where id = (select (pg_temp.ev()).id);
insert into priv.agenda_alertas (empresa_id, evento_id, usuario_id, marco) values (tests.empresa_id('A'), (select (pg_temp.ev()).id), tests.usuario_id('redator'), 'D0');
select tests.autenticar_como('redator');
select lives_ok($$ select pg_temp.protocola('imp', '2026-11-05 10:00-03') $$, 'protocola a segunda peça');
select tests.sair();
select is((select (pg_temp.ev()).base_data), '2026-11-03 10:00-03'::timestamptz, 'com duas peças sem resposta vale a mais antiga');
select is((select (pg_temp.ev()).data_limite_legal), '2026-11-06 23:59-03'::timestamptz, 'e o limite dela continua');

select tests.autenticar_como('redator');
select lives_ok($$ select pg_temp.responde('esc') $$, 'registra a resposta da primeira');
select tests.sair();
select is((select row((pg_temp.ev()).base_data, (pg_temp.ev()).status, (pg_temp.ev()).data_limite_legal)::text), row('2026-11-05 10:00-03'::timestamptz, 'sugerido', null::timestamptz)::text, 'passa a valer a segunda peça, com o limite a recalcular');
select is((select count(*)::int from priv.agenda_alertas where evento_id = (select (pg_temp.ev()).id)), 0, 'os avisos do prazo antigo saem, para o novo avisar');

select tests.autenticar_como('redator');
select lives_ok($$ select pg_temp.responde('imp') $$, 'registra a resposta da segunda');
select tests.sair();
select is((select (pg_temp.ev()).status), 'respondido', 'sem peça pendente o evento conclui');

select pg_temp.peca('imp2', 'impugnacao');
select tests.autenticar_como('redator');
select pg_temp.protocola('imp2', '2026-11-09 10:00-03');
select tests.sair();
select is((select row((pg_temp.ev()).base_data, (pg_temp.ev()).status)::text), row('2026-11-09 10:00-03'::timestamptz, 'sugerido')::text, 'peça nova reabre o evento concluído');
select is((select string_agg(depois || ': ' || motivo, ' | ' order by em, id) from priv.agenda_evento_historico where evento_id = (select (pg_temp.ev()).id) and campo = 'status'),
          'respondido: resposta registrada na peça | sugerido: peça aguardando resposta do órgão', 'o histórico diz por quê');
select is((select antes::timestamptz from priv.agenda_evento_historico where evento_id = (select (pg_temp.ev()).id) and campo = 'data_limite_legal'), '2026-11-06 23:59-03'::timestamptz, 'e guarda o limite que deixou de valer');

-- prazo que uma pessoa lançou (pedido feito fora do sistema) não é da peça
update priv.agenda_eventos set base_data = '2026-11-08 09:00-03', data_limite_legal = '2026-11-12 23:59-03', origem_prazo = 'manual' where id = (select (pg_temp.ev()).id);
select pg_temp.peca('esc2', 'esclarecimento');
select tests.autenticar_como('redator');
select pg_temp.protocola('esc2', '2026-11-04 10:00-03');
select tests.sair();
select is((select row((pg_temp.ev()).base_data, (pg_temp.ev()).data_limite_legal)::text), row('2026-11-08 09:00-03'::timestamptz, '2026-11-12 23:59-03'::timestamptz)::text, 'protocolar uma peça não troca o prazo lançado por uma pessoa');
select tests.autenticar_como('redator');
select pg_temp.responde('esc2'), pg_temp.responde('imp2');
select tests.sair();
select is((select row((pg_temp.ev()).status, (pg_temp.ev()).origem_prazo)::text), row('sugerido', 'manual')::text, 'nem a resposta da peça o conclui');
select * from finish();
rollback;
