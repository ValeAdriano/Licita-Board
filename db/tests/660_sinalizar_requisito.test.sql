-- Q-69 · a análise técnica sinaliza um requisito ao jurídico: vira sugestão com a citação e o motivo; quem decide é o jurídico.
begin;
set local search_path = tap;
select plan(17);

select tests.criar_empresas_ab();
select tests.criar_usuario('tecnico');
select tests.vincular('tecnico', 'A', 'OPERADOR', array['analises:visualizar', 'analises:editar']);
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['analises:visualizar', 'juridico:visualizar']);
select tests.criar_usuario('juridico');
select tests.vincular('juridico', 'A', 'JURIDICO', array['juridico:visualizar', 'juridico:elaborar_peca']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'r_' || lower(l), q.id from unnest(array['A', 'B']) l join priv.requisitos_item q on q.empresa_id = tests.empresa_id(l);
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
create function pg_temp.sinalizar(p_letra text, p_nome text, p_tipo text) returns text language sql as $$
  select priv.sinalizar_requisito(tests.empresa_id(p_letra), (select id from g where nome = p_nome), p_tipo, ' Só um fabricante atende a essa potência. ') $$;
grant execute on function pg_temp.sinalizar(text, text, text) to public;

select tests.autenticar_como('so_ver');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'impugnacao') $$, 'P0002', null, 'quem só vê não sinaliza');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'impugnacao') $$, 'P0002', null, 'B não sinaliza em A');
select throws_ok($$ select pg_temp.sinalizar('B', 'r_a', 'impugnacao') $$, 'P0002', null, 'nem o requisito de A pela própria empresa');
select tests.sair();

select tests.autenticar_como('tecnico');
select is(pg_temp.sinalizar('A', 'r_a', 'impugnacao'), 'nova', 'o técnico sinaliza');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'impugnacao') $$, '22023', null, 'o mesmo trecho não vai duas vezes');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'recurso') $$, '23514', null, 'só esclarecimento ou impugnação');
select is((select count(*)::int from priv.sugestoes_pecas), 0, 'o técnico não lê o módulo jurídico');
select tests.sair();
select results_eq($$ select titulo, trecho_edital, trecho_confere, duvida, viabilidade, fundamento, execucao_id, modelo_ia from priv.sugestoes_pecas where empresa_id = tests.empresa_id('A') $$,
  $$ values ('Requisito técnico: Potência mínima A'::text, 'potência mínima de 100 cv'::text, false, 'Só um fabricante atende a essa potência.'::text, null::text, null::text, null::uuid, null::text) $$,
  'leva a citação e o motivo; não inventa viabilidade nem fundamento, e o trecho ainda não conferido fica dito');

update priv.analise_linhas set citacao_verificada = true, pagina_edital = 7 where empresa_id = tests.empresa_id('A');
insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, data_limite_legal) select tests.empresa_id('A'), id, 'esclarecimento', now() - interval '1 day' from g where nome = 'ac';
select tests.autenticar_como('tecnico');
select is(pg_temp.sinalizar('A', 'r_a', 'esclarecimento'), 'intempestiva', 'prazo vencido: entra como intempestiva');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'esclarecimento') $$, '22023', null, 'e também não vai duas vezes');
select tests.sair();
select results_eq($$ select trecho_confere, pagina, prazo_legal is not null from priv.sugestoes_pecas where tipo = 'esclarecimento' $$, $$ values (true, 7, true) $$, 'com a página conferida pelo sistema e o prazo da agenda');

select tests.autenticar_como('juridico');
select lives_ok($$ select priv.aceitar_sugestao(tests.empresa_id('A'), (select id from priv.sugestoes_pecas where tipo = 'impugnacao')) $$, 'o jurídico aceita e abre a peça');
select lives_ok($$ select priv.descartar_sugestao(tests.empresa_id('A'), (select id from priv.sugestoes_pecas where tipo = 'esclarecimento'), 'O edital já responde no item 5.') $$, 'ou descarta com justificativa');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'esclarecimento') $$, 'P0002', null, 'sinalizar é de quem edita a análise');
select tests.sair();
select tests.autenticar_como('tecnico');
select is(pg_temp.sinalizar('A', 'r_a', 'esclarecimento'), 'intempestiva', 'o que foi descartado pode ser sinalizado de novo');
select tests.sair();
update priv.requisitos_item set citacao_edital = null where id = (select id from g where nome = 'r_a');
select tests.autenticar_como('tecnico');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'impugnacao') $$, '22023', null, 'sem citação do edital não há o que sinalizar');
select tests.sair();
update priv.requisitos_item set deleted_at = now() where id = (select id from g where nome = 'r_a');
select tests.autenticar_como('tecnico');
select throws_ok($$ select pg_temp.sinalizar('A', 'r_a', 'impugnacao') $$, 'P0002', null, 'requisito removido');
select tests.sair();
select * from finish();
rollback;
