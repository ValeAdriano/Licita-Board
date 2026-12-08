-- Isolamento A x B de priv.agenda_propostas: A lê só as próprias propostas; escrever só por função (ADR-013, regra 13).
begin;
set local search_path = tap;
select plan(6);

select tests.criar_empresas_ab();
select tests.cena_analise();

insert into priv.documentos_posteriores (empresa_id, acompanhamento_id, tipo, data_ato, link_publico, origem, id_externo, hash_conteudo, confianca)
select a.empresa_id, a.id, 'homologacao', current_date, 'https://pncp.gov.br/x', 'pncp', 'doc:1:1', repeat('a', 64), 'certa'
  from priv.acompanhamentos a;
insert into priv.agenda_propostas (empresa_id, acompanhamento_id, documento_posterior_id, data_base)
select d.empresa_id, d.acompanhamento_id, d.id, current_date from priv.documentos_posteriores d;

select tests.autenticar_como('usuario_a');
select ok(tests.leitura($$ select 1 from priv.agenda_propostas where empresa_id = tests.empresa_id('A') $$) > 0, 'A lê as propostas da própria empresa');
select ok(tests.leitura($$ select 1 from priv.agenda_propostas where empresa_id = tests.empresa_id('B') $$) <= 0, 'A não lê propostas de B');
select ok(tests.dml_bloqueado($$ update priv.agenda_propostas set status = 'descartada' where empresa_id = tests.empresa_id('B') $$), 'A não edita propostas de B');
select ok(tests.dml_bloqueado($$ delete from priv.agenda_propostas where empresa_id = tests.empresa_id('B') $$), 'A não apaga propostas de B');
select ok(tests.dml_bloqueado($$ insert into priv.agenda_propostas (empresa_id, acompanhamento_id, documento_posterior_id, data_base) values (tests.empresa_id('B'), gen_random_uuid(), gen_random_uuid(), current_date) $$), 'A não insere proposta em nome de B');
select ok(tests.dml_bloqueado($$ update priv.documentos_posteriores set hash_conteudo = repeat('b', 64) where empresa_id = tests.empresa_id('B') $$), 'A não altera as colunas novas de documentos posteriores de B');

select * from finish();
rollback;
