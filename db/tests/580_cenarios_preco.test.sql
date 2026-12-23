-- Fase 07 · 7.4: cenários de preço. Escrita por função, alçada do mínimo autorizado, insumo derruba aprovação na hora, piso sem margens, A x B.
begin;
set local search_path = tap;
select plan(54);

select tests.criar_empresas_ab();
select tests.criar_usuario('editor');
select tests.vincular('editor', 'A', 'OPERADOR', array['precos:visualizar', 'precos:editar', 'precos:ver_custos_margens', 'agenda:visualizar']);
select tests.criar_usuario('sessao');
select tests.vincular('sessao', 'A', 'OPERADOR', array['precos:visualizar', 'agenda:visualizar']);
select tests.criar_usuario('sem_preco');
select tests.vincular('sem_preco', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.criar_usuario('juridico');
select tests.vincular('juridico', 'A', 'JURIDICO', array['precos:visualizar', 'agenda:visualizar']);
select tests.criar_usuario('cliente');
select tests.vincular('cliente', 'A', 'CLIENTE', array['precos:visualizar', 'agenda:visualizar']);
select tests.criar_usuario('cego');
select tests.vincular('cego', 'A', 'OPERADOR', array['precos:visualizar', 'precos:editar', 'precos:aprovar']);
select tests.cena_analise();
select tests.cena_preco();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'prec' || case when empresa_id = tests.empresa_id('A') then '_a' else '_b' end, id from priv.precificacoes;
insert into g select 'part', participacao_id from priv.precificacoes where id = (select id from g where nome = 'prec_a');

create function pg_temp.salvar(p_letra text, p_prec text, p_tipo text, p_preco numeric, p_origem text default 'manual', p_melhor numeric default null) returns uuid language sql as $$
  select priv.salvar_cenario_preco(tests.empresa_id(p_letra), (select id from g where nome = p_prec), p_tipo, p_preco, p_origem, p_melhor, null) $$;
create function pg_temp.aprovar(p_letra text, p_nome text, p_just text, p_token uuid default null, p_visto numeric default 105) returns void language sql as $$
  select priv.aprovar_cenario_minimo(tests.empresa_id(p_letra), (select id from g where nome = p_nome), p_visto, p_just, p_token) $$;
-- simula o worker
create function pg_temp.calculou(p_abaixo boolean) returns void language sql as $$
  update priv.precificacoes set calculado_em = now(), hash_insumos = repeat('a', 64), preco_final_unit = 125, abaixo_do_minimo = false where id = (select id from g where nome = 'prec_a');
  update priv.cenarios_preco set calculado_em = now(), hash_insumos = repeat('a', 64), preco_unit = preco_informado_unit, total = preco_informado_unit * 10, abaixo_do_minimo = p_abaixo
   where precificacao_id = (select id from g where nome = 'prec_a') $$;
grant execute on function pg_temp.salvar(text, text, text, numeric, text, numeric), pg_temp.aprovar(text, text, text, uuid, numeric) to public;

-- grants
select ok(not has_table_privilege('vv_api', 'priv.cenarios_preco', 'insert, update, delete'), 'a API só lê; escreve por função');
select ok(not has_column_privilege('vv_worker', 'priv.cenarios_preco', 'preco_informado_unit', 'update') and not has_column_privilege('vv_worker', 'priv.cenarios_preco', 'empresa_id', 'update'), 'o worker não troca o preço informado nem a empresa');
select ok(not has_function_privilege('vv_api', 'priv.invalidar_preco(uuid, uuid)', 'execute') and not has_function_privilege('vv_api', 'priv.tem_proposta_final(uuid)', 'execute'), 'funções internas fora do alcance da API');

-- salvar
select tests.autenticar_como('sessao');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'alvo', 120) $$, 'P0002', null, 'sem precos/editar não salva');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'alvo', 120) $$, 'P0002', null, 'B não salva na empresa de A');
select throws_ok($$ select pg_temp.salvar('B', 'prec_a', 'alvo', 120) $$, 'P0002', null, 'B não usa a precificação de A');
select tests.sair();
select tests.autenticar_como('editor');
select lives_ok($$ insert into g select 'min', pg_temp.salvar('A', 'prec_a', 'minimo_autorizado', 105, 'manual', 100) $$, 'editor salva o mínimo autorizado');
select lives_ok($$ insert into g select 'alvo', pg_temp.salvar('A', 'prec_a', 'alvo', 110) $$, 'e o alvo');
select is(pg_temp.salvar('A', 'prec_a', 'alvo', 112), (select id from g where nome = 'alvo'), 'um cenário de cada tipo: salvar de novo troca o preço');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'livre', 1) $$, '23514', null, 'tipo fora dos quatro é recusado');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'alvo', -1) $$, '23514', null, 'preço negativo é recusado');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'alvo', null) $$, '22023', null, 'preço é obrigatório');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'inicial', 125, 'preco_aprovado') $$, '22023', null, 'só a aprovação do preço grava essa origem');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'alvo', null, 'resultado') $$, '22023', null, 'resultado só alimenta o pós-negociação');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'pos_negociacao', 1, 'resultado') $$, '22023', null, 'sem resultado registrado não há o que usar');
select throws_ok($$ select pg_temp.aprovar('A', 'min', null) $$, 'P0002', null, 'quem edita não aprova');
select tests.sair();
insert into priv.resultados_item (empresa_id, participacao_id, resultado_final, valor_final) values (tests.empresa_id('A'), (select id from g where nome = 'part'), 'arrematada', 104);
select tests.autenticar_como('editor');
select lives_ok($$ insert into g select 'pos', pg_temp.salvar('A', 'prec_a', 'pos_negociacao', 1, 'resultado') $$, 'usa o valor final registrado');
select is((select preco_informado_unit from priv.cenarios_preco where id = (select id from g where nome = 'pos')), 104::numeric, 'o valor vem do resultado, não do chamador');
select lives_ok($$ select priv.salvar_parametros_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), 10, 20, 10, 2, 'half_up', null, null, true, 'pregao', 5, 'total') $$, 'disputa pelo total');
select is((select preco_informado_unit from priv.cenarios_preco where id = (select id from g where nome = 'pos')), 10.4::numeric, 'o valor do resultado é refeito na nova base');
select is((select melhor_oferta from priv.cenarios_preco where id = (select id from g where nome = 'min')), null, 'e a melhor oferta por unidade não vira total');
select lives_ok($$ select pg_temp.salvar('A', 'prec_a', 'pos_negociacao', null, 'resultado') $$, 'de novo, pelo total');
select is((select preco_informado_unit from priv.cenarios_preco where id = (select id from g where nome = 'pos')), 10.4::numeric, 'valor total vira unitário');
select throws_ok($$ select priv.salvar_parametros_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), 10, 20, 10, 2, 'half_up', null, null, true, 'pregao', 101, 'total') $$, '23514', null, 'percentual do empate acima de 100 é recusado');
select tests.sair();

-- alçada
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante') $$, '22023', null, 'não aprova sem o worker calcular');
select tests.sair();
select pg_temp.calculou(true);
select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante') $$, 'P0002', null, 'B não aprova o cenário de A');
select throws_ok($$ select pg_temp.aprovar('B', 'min', 'Justificativa longa o bastante') $$, 'P0002', null, 'nem pela própria empresa');
select throws_ok($$ select priv.remover_cenario_preco(tests.empresa_id('B'), (select id from g where nome = 'min')) $$, 'P0002', null, 'nem remove');
select throws_ok($$ select priv.piso_autorizado(tests.empresa_id('B'), (select id from g where nome = 'part')) $$, 'P0002', null, 'nem lê o piso');
select tests.sair();
insert into g select 'token', tests.step_up('usuario_a', 'preco_abaixo_minimo');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.aprovar('A', 'alvo', 'Justificativa longa o bastante') $$, '22023', null, 'só o mínimo autorizado se aprova');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante', (select id from g where nome = 'token'), 104) $$, '22023', null, 'não aprova um preço diferente do que viu');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'curta', (select id from g where nome = 'token')) $$, '22023', null, 'abaixo do mínimo comercial exige justificativa');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante') $$, '42501', null, 'e reautenticação');
select lives_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante', (select id from g where nome = 'token')) $$, 'aprova com as duas');
select results_eq($$ select tipo, calculado_em is null from priv.cenarios_preco order by tipo $$, $$ values ('alvo'::text, true), ('minimo_autorizado', false), ('pos_negociacao', true) $$, 'os outros cenários esperam a comparação com o novo piso');
select throws_ok($$ select pg_temp.aprovar('A', 'min', 'Justificativa longa o bastante', (select id from g where nome = 'token')) $$, '42501', null, 'a reautenticação vale uma vez só');
select tests.sair();

-- piso sem custo nem margem
select tests.autenticar_como('sessao');
select is((select count(*)::int from priv.cenarios_preco), 0, 'sem ver_custos_margens não lê cenários');
select results_eq($$ select piso_unit, piso_total, base from priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, $$ values (105::numeric, 1050::numeric, 'total'::text) $$, 'mas vê o número do piso aprovado');
select tests.sair();
select tests.autenticar_como('sem_preco');
select throws_ok($$ select priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, 'P0002', null, 'sem precos/visualizar não vê o piso');
select tests.sair();
select tests.autenticar_como('juridico');
select throws_ok($$ select priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, 'P0002', null, 'jurídico não vê o piso');
select tests.sair();
select tests.autenticar_como('cliente');
select throws_ok($$ select priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, 'P0002', null, 'nem o cliente');
select tests.sair();

-- insumo novo derruba tudo na hora, antes do worker
select tests.autenticar_como('usuario_a');
select lives_ok($$ select priv.adicionar_linha_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), 'Frete', 'frete', 'custo', 'por_unidade', 5, null) $$, 'muda um custo');
select results_eq($$ select aprovado_em is null, aprovacao_derrubada, calculado_em is null from priv.cenarios_preco where id = (select id from g where nome = 'min') $$, $$ values (true, true, true) $$, 'a aprovação do piso cai e fica marcada');
select is_empty($$ select 1 from priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, 'o piso some para quem opera a sessão');
select throws_ok($$ select priv.aprovar_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), null, null) $$, '22023', null, 'o preço antigo não é aprovado enquanto o recálculo está na fila');
select tests.sair();
-- cenário calculado com custos antigos (hash diferente)
select pg_temp.calculou(false);
update priv.precificacoes set hash_insumos = repeat('b', 64) where id = (select id from g where nome = 'prec_a');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.aprovar('A', 'min', null) $$, '22023', null, 'cenário com custos antigos não é aprovado');
select throws_ok($$ select priv.aprovar_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), null, null, 124) $$, '22023', null, 'nem o preço, se mudou depois que a tela abriu');
select tests.sair();
-- quem não vê custos não aprova; precificação paralela não vira piso
select tests.autenticar_como('cego');
select throws_ok($$ select pg_temp.aprovar('A', 'min', null) $$, 'P0002', null, 'aprovar o mínimo exige ver custos');
select throws_ok($$ select priv.aprovar_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), null, null, 125) $$, '42501', null, 'aprovar o preço também');
select tests.sair();
insert into priv.precificacoes (empresa_id, participacao_id, produto_id, quantidade, created_at) select empresa_id, participacao_id, (select id from priv.produtos where empresa_id = tests.empresa_id('A') limit 1), 1, created_at + interval '1 minute' from priv.precificacoes where id = (select id from g where nome = 'prec_a');
insert into priv.cenarios_preco (empresa_id, precificacao_id, tipo, preco_informado_unit, preco_unit, total, calculado_em, aprovado_por, aprovado_em)
select empresa_id, id, 'minimo_autorizado', 1, 1, 1, now(), tests.usuario_id('usuario_a'), now() from priv.precificacoes where empresa_id = tests.empresa_id('A') and quantidade = 1;
select tests.autenticar_como('sessao');
select is_empty($$ select 1 from priv.piso_autorizado(tests.empresa_id('A'), (select id from g where nome = 'part')) $$, 'piso de precificação paralela não aparece');
select tests.sair();
select tests.autenticar_como('usuario_a');
-- aprovar o preço preenche o inicial
select priv.aprovar_preco(tests.empresa_id('A'), (select id from g where nome = 'prec_a'), null, null);
select results_eq($$ select preco_informado_unit, origem from priv.cenarios_preco where tipo = 'inicial' $$, $$ values (125::numeric, 'preco_aprovado'::text) $$, 'o inicial é o preço aprovado');
select tests.sair();
insert into priv.propostas (empresa_id, acompanhamento_id, versao, conteudo, total, status, arquivo_chave, arquivo_sha256)
select tests.empresa_id('A'), acompanhamento_id, 1, '[]', 0, 'final', 'k', repeat('a', 64) from priv.participacoes where id = (select id from g where nome = 'part');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select pg_temp.salvar('A', 'prec_a', 'inicial', 130) $$, '22023', null, 'com proposta final o inicial não muda');
select throws_ok($$ select priv.remover_cenario_preco(tests.empresa_id('A'), (select id from priv.cenarios_preco where tipo = 'inicial')) $$, '22023', null, 'nem é removido');
select lives_ok($$ select priv.remover_cenario_preco(tests.empresa_id('A'), (select id from g where nome = 'alvo')) $$, 'remove um cenário');
select tests.sair();

select * from finish();
rollback;
