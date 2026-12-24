-- Q-70 · matriz técnica do produto da concorrente: a pessoa informa o que viu, com a prova; o worker compara; A x B.
begin;
set local search_path = tap;
select plan(19);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['juridico:visualizar']);
select tests.cena_analise();
select tests.cena_resultado();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into priv.pareceres_recursais (empresa_id, participacao_id, concorrente) select empresa_id, participacao_id, 'Concorrente S/A' from priv.resultados_item;
insert into g select 'p_' || lower(l), r.id from unnest(array['A', 'B']) l join priv.pareceres_recursais r on r.empresa_id = tests.empresa_id(l);
insert into g select 'r_' || lower(l), q.id from unnest(array['A', 'B']) l join priv.requisitos_item q on q.empresa_id = tests.empresa_id(l);
with n as (insert into priv.requisitos_item (empresa_id, participacao_id, nome, operador, citacao_edital, origem) select empresa_id, participacao_id, 'Sugerido', 'sim', 'com ar-condicionado', 'ia' from priv.requisitos_item where id = (select id from g where nome = 'r_a') returning id) insert into g select 'r_ia', id from n;
create function pg_temp.conferir(p_letra text, p_parecer text, p_req text, p_numero numeric, p_texto text, p_prova text) returns uuid language sql as $$
  select priv.conferir_produto_concorrente(tests.empresa_id(p_letra), (select id from g where nome = p_parecer), (select id from g where nome = p_req), p_numero, p_texto, null, null, p_prova) $$;
grant execute on function pg_temp.conferir(text, text, text, numeric, text, text) to public;

select tests.autenticar_como('so_ver');
select is((select array_agg(id) from priv.requisitos_do_parecer(tests.empresa_id('A'), (select id from g where nome = 'p_a'))), array[(select id from g where nome = 'r_a')], 'quem vê o parecer vê os requisitos do item, sem a sugestão da IA que ninguém confirmou');
select throws_ok($$ select pg_temp.conferir('A', 'p_a', 'r_a', 90, null, 'Ficha, p. 2') $$, 'P0002', null, 'só visualizar não grava');
select tests.sair();
select tests.autenticar_como('usuario_a');
select lives_ok($$ insert into g select 'c', pg_temp.conferir('A', 'p_a', 'r_a', 90, null, ' Ficha, p. 2 ') $$, 'registra o que está na ficha dela');
select throws_ok($$ select pg_temp.conferir('A', 'p_a', 'r_a', 90, null, ' ') $$, '23514', null, 'sem dizer onde está, não entra');
select throws_ok($$ select pg_temp.conferir('A', 'p_a', 'r_a', 90, 'noventa', 'Ficha, p. 2') $$, '23514', null, 'um valor só');
select throws_ok($$ select pg_temp.conferir('A', 'p_a', 'r_a', null, null, 'Ficha, p. 2') $$, '23514', null, 'e nunca nenhum');
select throws_ok($$ select pg_temp.conferir('A', 'p_a', 'r_ia', 90, null, 'Ficha, p. 2') $$, 'P0002', null, 'sugestão da IA não confirmada não se confere');
select throws_ok($$ select priv.conferir_numero_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'c'), 'Liquidez geral', 1, 1, 'minimo', 1, null) $$, 'P0002', null, 'linha de requisito não vira número');
select tests.sair();
select is((select count(*)::int from ops.jobs where tipo = 'validar_parecer' and empresa_id = tests.empresa_id('A')), 1, 'pede a comparação ao worker');
set local role vv_worker;
select lives_ok($$ update priv.parecer_conferencias set situacao = 'nao_atende' where requisito_id is not null $$, 'o worker grava a situação');
select throws_ok($$ update priv.parecer_conferencias set oferta_numero = 200 $$, '42501', null, 'mas não muda o que a pessoa informou');
reset role;
select tests.autenticar_como('usuario_a');
select lives_ok($$ select pg_temp.conferir('A', 'p_a', 'r_a', 110, null, 'Ficha, p. 3') $$, 'corrige');
select ok((select count(*) = 1 and bool_and(situacao is null and oferta_numero = 110 and prova = 'Ficha, p. 3') from priv.parecer_conferencias), 'uma linha por requisito, e a situação antiga sai');
select tests.sair();

-- =============================================================== A x B
select tests.autenticar_como('usuario_b');
select is_empty($$ select * from priv.requisitos_do_parecer(tests.empresa_id('A'), (select id from g where nome = 'p_a')) $$, 'B não lê os requisitos de A');
select throws_ok($$ select pg_temp.conferir('B', 'p_a', 'r_a', 90, null, 'x') $$, 'P0002', null, 'B não confere no parecer de A');
select throws_ok($$ select pg_temp.conferir('B', 'p_b', 'r_a', 90, null, 'x') $$, 'P0002', null, 'nem usa o requisito de A no próprio parecer');
select throws_ok($$ select priv.remover_conferencia_concorrente(tests.empresa_id('B'), (select id from g where nome = 'c')) $$, 'P0002', null, 'nem remove');
select tests.sair();
select tests.autenticar_como('usuario_a');
select lives_ok($$ select priv.remover_conferencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'c')) $$, 'desfaz');
select tests.sair();
select is_empty($$ select 1 from priv.parecer_conferencias $$, 'e some');
select * from finish();
rollback;
