-- Isolamento A x B de priv.declaracoes: A lê só o que é seu; a API não tem DML direto (só funções), então escrever, nem na própria empresa
-- nem na de B, é negado (ADR-013, regra 13). As funções de escrita são testadas em 600_declaracoes.test.sql.
begin;
set local search_path = tap;
select plan(6);

select tests.criar_empresas_ab();
select tests.cena_analise();
insert into priv.declaracoes (empresa_id, acompanhamento_id, titulo, texto) select empresa_id, id, 'Declaração', 'Texto da declaração' from priv.acompanhamentos;

select tests.autenticar_como('usuario_a');
select isnt_empty($$ select 1 from priv.declaracoes where empresa_id = tests.empresa_id('A') $$, 'A lê as linhas da própria empresa');
select is_empty($$ select 1 from priv.declaracoes where empresa_id = tests.empresa_id('B') $$, 'A não lê linhas de B');
select throws_ok($$ update priv.declaracoes set titulo = titulo where empresa_id = tests.empresa_id('A') $$, '42501', null, 'nem a própria linha se edita sem a função');
select throws_ok($$ update priv.declaracoes set titulo = titulo where empresa_id = tests.empresa_id('B') $$, '42501', null, 'A não edita linhas de B');
select throws_ok($$ delete from priv.declaracoes where empresa_id = tests.empresa_id('B') $$, '42501', null, 'A não apaga linhas de B');
select throws_ok($$ insert into priv.declaracoes (empresa_id, acompanhamento_id, titulo, texto) values (tests.empresa_id('B'), gen_random_uuid(), 'Declaração', 'Texto da declaração') $$, '42501', null, 'A não insere linhas em nome de B');

select * from finish();
rollback;
