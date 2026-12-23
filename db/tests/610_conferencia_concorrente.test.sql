-- Conferência da habilitação da concorrente (10.4): só quem elabora peça grava, por função; o worker grava a situação; mudou a data ou a exigência, refaz; A x B.
begin;
set local search_path = tap;
select plan(26);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['juridico:visualizar']);
select tests.cena_analise();
select tests.cena_resultado();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into priv.pareceres_recursais (empresa_id, participacao_id, concorrente) select empresa_id, participacao_id, 'Concorrente S/A' from priv.resultados_item;
insert into g select 'p_' || lower(l), r.id from unnest(array['A', 'B']) l join priv.pareceres_recursais r on r.empresa_id = tests.empresa_id(l);
insert into g select 'ac_' || lower(l), a.id from unnest(array['A', 'B']) l join priv.acompanhamentos a on a.empresa_id = tests.empresa_id(l);
insert into priv.checklist_exigencias (empresa_id, acompanhamento_id, tipo_id, aplicavel)
select a.empresa_id, a.id, t.id, t.slug = 'cnd_federal' from priv.acompanhamentos a, pub.tipos_documento t where t.slug = 'cnd_federal' or (t.slug = 'contrato_social' and a.empresa_id = tests.empresa_id('A'));
insert into g select 'ex_' || lower(l), e.id from unnest(array['A', 'B']) l join priv.checklist_exigencias e on e.empresa_id = tests.empresa_id(l) and e.aplicavel;
insert into g select 'ex_na', id from priv.checklist_exigencias where not aplicavel;

select tests.autenticar_como('so_ver');
select is((select array_agg(exigencia_id) from priv.exigencias_do_parecer(tests.empresa_id('A'), (select id from g where nome = 'p_a'))), array[(select id from g where nome = 'ex_a')], 'quem vê o parecer vê as exigências aplicáveis do edital, mesmo sem o módulo de documentos');
select throws_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_a'), true, null, true, null) $$, 'P0002', null, 'só visualizar não grava');
select throws_ok($$ select priv.conferir_numero_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), null, 'Liquidez geral', 1, 1, 'minimo', 1, null) $$, 'P0002', null, 'nem número');

select tests.sair();
select tests.autenticar_como('usuario_a');
select throws_ok($$ insert into priv.parecer_conferencias (empresa_id, parecer_id) values (tests.empresa_id('A'), (select id from g where nome = 'p_a')) $$, '42501', null, 'sem escrita direta');
select lives_ok($$ insert into g select 'c1', priv.conferir_exigencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_a'), true, '2026-12-09', false, ' Habilitação, p. 14 ') $$, 'registra o documento conferido');
select throws_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_a'), false, '2026-12-09', false, null) $$, '23514', null, 'não apresentado não tem validade');
select throws_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_na'), true, null, true, null) $$, 'P0002', null, 'exigência não aplicável não se confere');
select lives_ok($$ insert into g select 'n1', priv.conferir_numero_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), null, 'Liquidez geral', -90, 100, 'minimo', 1, 'Balanço, p. 3') $$, 'registra o número');
select throws_ok($$ select priv.conferir_numero_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), null, 'Liquidez geral', 1, -100, 'minimo', 1, null) $$, '23514', null, 'divisor negativo não entra');
select throws_ok($$ select priv.conferir_numero_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'c1'), 'Liquidez geral', 1, 1, 'minimo', 1, null) $$, 'P0002', null, 'linha de documento não vira número');
select tests.sair();
select is((select count(*)::int from ops.jobs where tipo = 'validar_parecer' and empresa_id = tests.empresa_id('A')), 2, 'cada conferência pede o cálculo ao worker');

set local role vv_worker;
select lives_ok($$ update priv.parecer_conferencias set situacao = 'vencido', sessao = '2026-12-10', aviso = 'x' where exigencia_id is not null $$, 'o worker grava a situação');
select throws_ok($$ update priv.parecer_conferencias set validade = '2030-01-01' $$, '42501', null, 'o worker não muda o que a pessoa informou');
reset role;
select tests.autenticar_como('usuario_a');
select lives_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_a'), true, '2026-12-20', false, null) $$, 'corrige o que foi conferido');
select ok((select count(*) = 1 and bool_and(situacao is null and aviso is null and prova is null) from priv.parecer_conferencias where exigencia_id = (select id from g where nome = 'ex_a')), 'uma linha por exigência, e a situação antiga sai até o novo cálculo');
select tests.sair();

update priv.acompanhamentos set data_abertura = now() where id in (select id from g where nome in ('ac_a', 'ac_b'));
update priv.checklist_exigencias set conferencia_manual = true where id = (select id from g where nome = 'ex_a');
update priv.acompanhamentos set abertura_reconfirmar = true where id = (select id from g where nome = 'ac_a');
select is((select count(*)::int from ops.jobs where tipo = 'validar_parecer' and empresa_id = tests.empresa_id('A')), 6, 'mudou a data da sessão, a certeza sobre ela ou a exigência: refaz');
select is((select count(*)::int from ops.jobs where tipo = 'validar_parecer' and empresa_id = tests.empresa_id('B')), 0, 'parecer sem conferência não gera trabalho');

-- =============================================================== A x B
select tests.autenticar_como('usuario_b');
select is_empty($$ select * from priv.exigencias_do_parecer(tests.empresa_id('A'), (select id from g where nome = 'p_a')) $$, 'B não lê as exigências de A');
select throws_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('B'), (select id from g where nome = 'p_a'), (select id from g where nome = 'ex_a'), true, null, true, null) $$, 'P0002', null, 'B não confere no parecer de A');
select throws_ok($$ select priv.conferir_exigencia_concorrente(tests.empresa_id('B'), (select id from g where nome = 'p_b'), (select id from g where nome = 'ex_a'), true, null, true, null) $$, 'P0002', null, 'nem usa a exigência de A no próprio parecer');
select throws_ok($$ select priv.conferir_numero_concorrente(tests.empresa_id('B'), (select id from g where nome = 'p_b'), (select id from g where nome = 'n1'), 'Liquidez geral', 1, 1, 'minimo', 1, null) $$, 'P0002', null, 'nem edita o número de A');
select throws_ok($$ select priv.remover_conferencia_concorrente(tests.empresa_id('B'), (select id from g where nome = 'n1')) $$, 'P0002', null, 'nem remove');
select tests.sair();
select tests.autenticar_como('usuario_a');
select lives_ok($$ select priv.remover_conferencia_concorrente(tests.empresa_id('A'), (select id from g where nome = 'n1')) $$, 'A remove o próprio número');
select is((select count(*)::int from priv.parecer_conferencias), 1, 'só ele sai');

select tests.sair();
update priv.pareceres_recursais set concorrente = 'Concorrente S/A' where id = (select id from g where nome = 'p_a');
select is((select count(*)::int from priv.parecer_conferencias), 1, 'salvar com o mesmo nome não apaga nada');
update priv.pareceres_recursais set concorrente = 'Outra Ltda' where id = (select id from g where nome = 'p_a');
select is((select count(*)::int from priv.parecer_conferencias), 0, 'trocou a concorrente: o que era da anterior sai');

select * from finish();
rollback;
