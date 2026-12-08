-- Fase 13 · 13.5-b2: gravação idempotente de atos do PNCP, propostas de agenda (CA-3, CA-4, CA-5, CA-6).
begin;
set local search_path = tap;
select plan(34);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'ac_a', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
insert into g select 'ac_b', id from priv.acompanhamentos where empresa_id = tests.empresa_id('B');

-- estrutura e grants
select ok(not has_table_privilege('vv_worker', 'priv.agenda_propostas', 'insert'), 'worker não escreve proposta direto');
select ok(not has_table_privilege('vv_worker', 'priv.documentos_posteriores', 'insert'), 'worker não insere documento posterior direto');
select ok(not has_table_privilege('vv_api', 'priv.agenda_propostas', 'insert, update, delete'), 'a API só lê propostas');
select ok(has_function_privilege('vv_worker', 'priv.gravar_ato_pncp(uuid, jsonb, uuid)', 'execute'), 'worker executa a função de gravação');
select ok(not has_function_privilege('vv_api', 'priv.gravar_ato_pncp(uuid, jsonb, uuid)', 'execute'), 'API não executa a função de gravação');

select ok(not has_function_privilege('vv_worker', 'priv.confirmar_proposta_agenda(uuid, uuid, text, timestamptz, text)', 'execute'), 'worker não confirma proposta');
select ok(not has_function_privilege('vv_worker', 'priv.descartar_proposta_agenda(uuid, uuid)', 'execute'), 'worker não descarta proposta');
select ok(not has_function_privilege('vv_api', 'ops.enfileirar_atos_pncp(uuid, date)', 'execute'), 'API não enfileira o monitoramento');

-- CA-3: a mesma compra acompanhada por A e B gera uma linha por empresa; repetir não duplica; retificação atualiza sem proposta nova
set local role vv_worker;
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"homologacao","data_ato":"2024-05-02","link_publico":"https://pncp.gov.br/x/1","confianca":"certa","id_externo":"doc:C:7","hash_conteudo":"1111111111111111111111111111111111111111111111111111111111111111"}'::jsonb), 'novo', 'A: ato novo');
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_b'),
  '{"tipo":"homologacao","data_ato":"2024-05-02","link_publico":"https://pncp.gov.br/x/1","confianca":"certa","id_externo":"doc:C:7","hash_conteudo":"1111111111111111111111111111111111111111111111111111111111111111"}'::jsonb), 'novo', 'B: o mesmo ato gera linha própria');
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"homologacao","data_ato":"2024-05-02","link_publico":"https://pncp.gov.br/x/1","confianca":"certa","id_externo":"doc:C:7","hash_conteudo":"1111111111111111111111111111111111111111111111111111111111111111"}'::jsonb), 'igual', 'CA-3: segunda rodada não duplica');
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"homologacao","data_ato":"2024-05-03","link_publico":"https://pncp.gov.br/x/2","confianca":"certa","id_externo":"doc:C:7","hash_conteudo":"2222222222222222222222222222222222222222222222222222222222222222"}'::jsonb), 'atualizado', 'CA-3: retificação atualiza');
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"outro","data_ato":"2024-05-03","link_publico":"https://pncp.gov.br/x/3","confianca":"provavel","id_externo":"doc:C:8","hash_conteudo":"3333333333333333333333333333333333333333333333333333333333333333"}'::jsonb), 'novo', 'ato "outro" também é gravado');
reset role;
select is((select count(*) from priv.documentos_posteriores where origem = 'pncp' and id_externo = 'doc:C:7')::int, 2, 'uma linha por empresa');
select is((select count(*) from priv.agenda_propostas)::int, 2, 'CA-3: uma proposta por empresa, retificação e ato "outro" não criam outra');
select is((select data_ato from priv.documentos_posteriores where acompanhamento_id = (select id from g where nome = 'ac_a') and id_externo = 'doc:C:7'), date '2024-05-03', 'retificação trocou a data');
select is((select count(*) from priv.agenda_eventos where acompanhamento_id in (select id from g))::int, 0, 'CA-5: nenhum evento sem confirmação');
select is((select count(*) from core.notificacoes where tipo = 'ato_pncp' and empresa_id = tests.empresa_id('A'))::int, 2, 'notificação genérica para quem vê a agenda (admin e leitor), uma só por pessoa');

-- confirmar/descartar: B e quem só visualiza recebem 404 (P0002); A confirma
select throws_ok($$ select priv.gravar_ato_pncp((select id from g where nome = 'ac_a'), '{"tipo":"outro","data_ato":"2024-05-03","id_externo":"doc:C:20","hash_conteudo":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}'::jsonb) $$, '22023', null, 'confiança ausente é recusada');
select throws_ok($$ select priv.gravar_ato_pncp((select id from g where nome = 'ac_a'), '{"tipo":"outro","data_ato":"2024-13-99","confianca":"certa","id_externo":"doc:C:21","hash_conteudo":"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}'::jsonb) $$, '22023', null, 'data inválida é recusada');
select tests.autenticar_como('usuario_b');
select throws_ok($$ select priv.confirmar_proposta_agenda(tests.empresa_id('A'), (select id from priv.agenda_propostas limit 1), 'razoes_recurso', now() + interval '3 days', 'conferido no portal') $$, 'P0002', null, 'B não confirma proposta de A');
select tests.sair();
select tests.autenticar_como('so_ver');
select throws_ok($$ select priv.confirmar_proposta_agenda(tests.empresa_id('A'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('A')), 'razoes_recurso', now() + interval '3 days', 'conferido no portal') $$, 'P0002', null, 'sem agenda/editar não confirma');
select tests.sair();
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.confirmar_proposta_agenda(tests.empresa_id('A'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('A')), 'razoes_recurso', now() + interval '3 days', 'curta') $$, '22023', null, 'justificativa curta é recusada');
select lives_ok($$ insert into g select 'ev', priv.confirmar_proposta_agenda(tests.empresa_id('A'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('A')), 'razoes_recurso', now() + interval '3 days', 'conferido no portal') $$, 'A confirma');
select throws_ok($$ select priv.confirmar_proposta_agenda(tests.empresa_id('A'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('A')), 'razoes_recurso', now() + interval '3 days', 'conferido no portal') $$, '22023', null, 'proposta decidida não confirma de novo');
select tests.sair();
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.descartar_proposta_agenda(tests.empresa_id('B'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('B'))) $$, 'P0002', null, 'A não descarta proposta de B');
select tests.sair();
select tests.autenticar_como('usuario_b');
select lives_ok($$ select priv.descartar_proposta_agenda(tests.empresa_id('B'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('B'))) $$, 'B descarta a própria');
select throws_ok($$ select priv.descartar_proposta_agenda(tests.empresa_id('B'), (select id from priv.agenda_propostas where empresa_id = tests.empresa_id('B'))) $$, '22023', null, 'proposta decidida não descarta de novo');
select tests.sair();
select is((select origem_prazo || '/' || provisorio::text from priv.agenda_eventos where id = (select id from g where nome = 'ev')), 'manual/true', 'evento nasce manual e provisório');

-- CA-4: casamento com o registro manual não duplica; removido pela pessoa não volta
insert into priv.documentos_posteriores (empresa_id, acompanhamento_id, tipo, data_ato, numero, link_publico)
values (tests.empresa_id('A'), (select id from g where nome = 'ac_a'), 'ata_registro_precos', '2024-06-01', '31', 'https://exemplo.test/ata');
insert into g select 'man', id from priv.documentos_posteriores where tipo = 'ata_registro_precos';
set local role vv_worker;
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"ata_registro_precos","numero":"00031","data_ato":"2024-06-01","link_publico":"https://pncp.gov.br/a","confianca":"certa","id_externo":"ata:Z","hash_conteudo":"9999999999999999999999999999999999999999999999999999999999999999"}'::jsonb, (select id from g where nome = 'man')), 'casado', 'CA-4: ato já registrado à mão é casado');
reset role;
select is((select count(*) from priv.documentos_posteriores where tipo = 'ata_registro_precos')::int, 1, 'CA-4: não duplicou o manual');
update priv.documentos_posteriores set deleted_at = now(), removido_por = tests.usuario_id('usuario_a'), removido_motivo = 'removido de teste' where id = (select id from g where nome = 'man');
set local role vv_worker;
select is(priv.gravar_ato_pncp((select id from g where nome = 'ac_a'),
  '{"tipo":"ata_registro_precos","numero":"00031","data_ato":"2024-06-01","confianca":"certa","id_externo":"ata:Z","hash_conteudo":"9999999999999999999999999999999999999999999999999999999999999999"}'::jsonb), 'removido', 'removido pela pessoa não volta');
reset role;

-- documento removido: a proposta some da leitura
update priv.documentos_posteriores set deleted_at = now(), removido_por = tests.usuario_id('usuario_a'), removido_motivo = 'removido de teste'
 where id = (select documento_posterior_id from priv.agenda_propostas where empresa_id = tests.empresa_id('A'));
select tests.autenticar_como('usuario_a');
select is(tests.leitura($$ select 1 from priv.agenda_propostas where empresa_id = tests.empresa_id('A') $$), 0::bigint, 'proposta de documento removido some');
select tests.sair();

-- link de ato do PNCP só em domínio pncp.gov.br
select throws_ok($$ update priv.documentos_posteriores set link_publico = 'https://evil.example.com/x' where origem = 'pncp' and empresa_id = tests.empresa_id('A') $$,
  '23514', null, 'link de origem pncp fora do domínio é recusado');

select * from finish();
rollback;
