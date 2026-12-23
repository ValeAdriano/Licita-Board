-- Isolamento A x B de priv.cenarios_preco: A lê só o que é seu; a API não tem DML direto (só funções), então escrever, nem na própria
-- empresa nem na de B, é negado (ADR-013, regra 13). As funções de escrita são testadas em 580_cenarios_preco.test.sql.
begin;
set local search_path = tap;
select plan(5);

select tests.criar_empresas_ab();
select tests.cena_analise();
select tests.cena_preco();
insert into priv.cenarios_preco (empresa_id, precificacao_id, tipo, preco_informado_unit) select empresa_id, id, 'alvo', 120 from priv.precificacoes;

select tests.autenticar_como('usuario_a');
select isnt_empty($$ select 1 from priv.cenarios_preco where empresa_id = tests.empresa_id('A') $$, 'A lê as linhas da própria empresa');
select is_empty($$ select 1 from priv.cenarios_preco where empresa_id = tests.empresa_id('B') $$, 'A não lê linhas de B');
select throws_ok($$ update priv.cenarios_preco set observacao = observacao where empresa_id = tests.empresa_id('B') $$, '42501', null, 'A não edita linhas de B');
select throws_ok($$ delete from priv.cenarios_preco where empresa_id = tests.empresa_id('B') $$, '42501', null, 'A não apaga linhas de B');
select throws_ok($$ insert into priv.cenarios_preco (empresa_id, precificacao_id, tipo, preco_informado_unit) values (tests.empresa_id('B'), gen_random_uuid(), 'alvo', 1) $$, '42501', null, 'A não insere linhas em nome de B');

select * from finish();
rollback;
