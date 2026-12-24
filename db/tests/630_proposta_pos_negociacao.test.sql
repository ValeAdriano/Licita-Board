-- Q-66 · preço após a negociação: alçada do mínimo, e a proposta final sai só com os itens negociados e por esse preço.
begin;
set local search_path = tap;
select plan(22);

select tests.criar_empresas_ab();
select tests.cena_analise();
select tests.cena_preco();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'prec', id from priv.precificacoes where empresa_id = tests.empresa_id('A');
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
update priv.precificacoes set calculado_em = now(), hash_insumos = repeat('a', 64), preco_final_unit = 125, total_proposta = 1250, aprovado_em = now(), aprovado_por = tests.usuario_id('usuario_a')
 where id = (select id from g where nome = 'prec');
create function pg_temp.salvar(p_tipo text, p_preco numeric) returns uuid language sql as $$
  select priv.salvar_cenario_preco(tests.empresa_id('A'), (select id from g where nome = 'prec'), p_tipo, p_preco, 'manual', null, null) $$;
create function pg_temp.aprovar(p_nome text, p_visto numeric, p_just text default null, p_token uuid default null) returns void language sql as $$
  select priv.aprovar_cenario_minimo(tests.empresa_id('A'), (select id from g where nome = p_nome), p_visto, p_just, p_token) $$;
create function pg_temp.propor(p_tipo text) returns uuid language sql as $$
  select priv.criar_proposta(tests.empresa_id('A'), (select id from g where nome = 'ac'), null, p_tipo, 60, 30, 12, null, null) $$;
-- simula o worker
create function pg_temp.calculou(p_tipo text, p_minimo boolean, p_piso boolean) returns void language sql as $$
  update priv.cenarios_preco set calculado_em = now(), hash_insumos = repeat('a', 64), preco_unit = preco_informado_unit, total = preco_informado_unit * 10, abaixo_do_minimo = p_minimo, abaixo_do_autorizado = p_piso
   where precificacao_id = (select id from g where nome = 'prec') and tipo = p_tipo $$;
grant execute on function pg_temp.salvar(text, numeric), pg_temp.aprovar(text, numeric, text, uuid), pg_temp.propor(text) to public;

select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.propor('final') $$, '22023', 'nenhum item com preço após a negociação aprovado (informe e aprove na formação de preços)', 'sem preço negociado aprovado não há proposta final');
select lives_ok($$ insert into g select 'pos', pg_temp.salvar('pos_negociacao', 110) $$, 'informa o preço negociado');
select throws_ok($$ select pg_temp.aprovar('pos', 110) $$, '22023', null, 'não aprova antes do cálculo');
select tests.sair();
select pg_temp.calculou('pos_negociacao', false, false);
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.propor('final') $$, '22023', null, 'calculado mas não aprovado ainda não vale');
select throws_ok($$ select pg_temp.aprovar('pos', 109) $$, '22023', null, 'não aprova um preço diferente do que viu');
select lives_ok($$ select pg_temp.aprovar('pos', 110) $$, 'acima dos mínimos aprova sem reautenticar');
select lives_ok($$ insert into g select 'final', pg_temp.propor('final') $$, 'cria a proposta final');
select results_eq($$ select tipo, total, conteudo->0->>'valor_unitario', conteudo->0->>'valor_total' from priv.propostas where id = (select id from g where nome = 'final') $$,
                  $$ values ('final'::text, 1100.0000::numeric, '110.000000'::text, '1100.0000'::text) $$, 'com o preço negociado');
select lives_ok($$ insert into g select 'inicial', pg_temp.propor('inicial') $$, 'a inicial continua possível');
select is((select total from priv.propostas where id = (select id from g where nome = 'inicial')), 1250.0000, 'e continua com o preço aprovado');
select tests.sair();

-- abaixo do piso já aprovado: alçada, mesmo com margem acima do mínimo
insert into g select 'token', tests.step_up('usuario_a', 'preco_abaixo_minimo');
select pg_temp.calculou('pos_negociacao', false, true);
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.aprovar('pos', 110, 'curta') $$, '22023', null, 'abaixo do piso autorizado exige justificativa');
select throws_ok($$ select pg_temp.aprovar('pos', 110, 'Contrato estratégico do ano') $$, '42501', null, 'e reautenticação');
select lives_ok($$ select pg_temp.aprovar('pos', 110, 'Contrato estratégico do ano', (select id from g where nome = 'token')) $$, 'aprova com as duas');
select isnt((select calculado_em from priv.cenarios_preco where id = (select id from g where nome = 'pos')), null, 'aprovar o negociado não manda recalcular os outros');

-- piso aprovado depois do negociado: o que ficou abaixo perde a aprovação, mesmo a justificada sob o piso antigo; o que ficou acima mantém
insert into g select 'piso', pg_temp.salvar('minimo_autorizado', 105);
select tests.sair();
select pg_temp.calculou('minimo_autorizado', false, null);
select tests.autenticar_como('usuario_a');
select lives_ok($$ select pg_temp.aprovar('piso', 105) $$, 'aprova um piso abaixo do negociado');
select isnt((select aprovado_em from priv.cenarios_preco where id = (select id from g where nome = 'pos')), null, 'o negociado acima do piso continua aprovado');
select pg_temp.salvar('minimo_autorizado', 115);
select tests.sair();
select pg_temp.calculou('minimo_autorizado', false, null);
select tests.autenticar_como('usuario_a');
select pg_temp.aprovar('piso', 115);
select results_eq($$ select aprovado_em is null, aprovacao_derrubada from priv.cenarios_preco where id = (select id from g where nome = 'pos') $$, $$ values (true, true) $$, 'o negociado abaixo do novo piso perde a aprovação');
select throws_ok($$ select pg_temp.propor('final') $$, '22023', null, 'e não sai proposta final por ele');
select tests.sair();
select pg_temp.calculou('pos_negociacao', false, false);
select tests.autenticar_como('usuario_a');
select pg_temp.aprovar('pos', 110);

-- item só na proposta final quando negociado; precificação paralela não repete o item
select tests.sair();
insert into priv.precificacoes (empresa_id, participacao_id, produto_id, quantidade, calculado_em, preco_final_unit, total_proposta, aprovado_por, aprovado_em, created_at)
select empresa_id, participacao_id, (select id from priv.produtos where empresa_id = tests.empresa_id('A') limit 1), 1, now(), 1, 1, aprovado_por, now(), created_at + interval '1 minute' from priv.precificacoes where id = (select id from g where nome = 'prec');
select tests.autenticar_como('usuario_a');
insert into g select 'outra', pg_temp.propor('inicial');
select is((select jsonb_array_length(conteudo) from priv.propostas where id = (select id from g where nome = 'outra')), 1, 'precificação paralela não repete o item');

-- mudar um custo derruba também o negociado
select lives_ok($$ select priv.adicionar_linha_preco(tests.empresa_id('A'), (select id from g where nome = 'prec'), 'Frete', 'frete', 'custo', 'por_unidade', 5, null) $$, 'muda um custo');
select results_eq($$ select aprovado_em is null, aprovacao_derrubada from priv.cenarios_preco where id = (select id from g where nome = 'pos') $$, $$ values (true, true) $$, 'a aprovação do negociado cai');
select throws_ok($$ select pg_temp.propor('final') $$, '22023', null, 'e a proposta final espera a nova aprovação');
select * from finish();
rollback;
