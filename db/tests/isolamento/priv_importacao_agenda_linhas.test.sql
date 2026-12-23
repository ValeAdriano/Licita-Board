-- Isolamento A x B de priv.importacao_agenda_linhas: A lê só o que é seu; escrever só por função (ADR-013, regra 13).
begin;
set local search_path = tap;
select plan(5);

select tests.criar_empresas_ab();
select tests.cena_analise();
select tests.cena_cadastros();
insert into priv.importacoes_agenda (empresa_id, documento_id, versao_id)
select v.empresa_id, v.documento_id, v.id from priv.documento_versoes v where v.empresa_id in (tests.empresa_id('A'), tests.empresa_id('B'));
insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados) select empresa_id, id, 2, '["x"]' from priv.importacoes_agenda;

select tests.autenticar_como('usuario_a');
select ok(tests.leitura($$ select 1 from priv.importacao_agenda_linhas where empresa_id = tests.empresa_id('A') $$) > 0, 'A lê as linhas da própria empresa');
select ok(tests.leitura($$ select 1 from priv.importacao_agenda_linhas where empresa_id = tests.empresa_id('B') $$) <= 0, 'A não lê linhas de B');
select ok(tests.dml_bloqueado($$ update priv.importacao_agenda_linhas set resultado = 'duplicada' where empresa_id = tests.empresa_id('B') $$), 'A não edita linhas de B');
select ok(tests.dml_bloqueado($$ delete from priv.importacao_agenda_linhas where empresa_id = tests.empresa_id('B') $$), 'A não apaga linhas de B');
select ok(tests.dml_bloqueado($$ insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados) values (tests.empresa_id('B'), gen_random_uuid(), 1, '[]') $$), 'A não insere linhas em nome de B');

select * from finish();
rollback;
