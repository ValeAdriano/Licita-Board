-- Fase 05 · RF-05.13: importação da planilha da agenda. Permissão, estados, mapeamento e gravação só na confirmação.
begin;
set local search_path = tap;
select plan(38);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['agenda:visualizar', 'editais:visualizar']);
select tests.criar_usuario('sem_edital');
select tests.vincular('sem_edital', 'A', 'OPERADOR', array['agenda:visualizar', 'agenda:cadastrar']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;

-- edital sem data de abertura e outro com, ambos fora da agenda
with e as (
  insert into pub.editais (fonte_id, id_externo, orgao_id, numero_edital, objeto, hash_conteudo, data_encerramento_propostas, portal)
  select (select id from ops.fontes where slug = 'pncp'), 'PLAN-' || n, (select id from pub.orgaos limit 1), n || '/2026', 'x', repeat('a', 64),
         case when n = 2 then timestamptz '2026-12-20 10:00-03' end, case when n = 2 then 'Portal do edital' end
    from generate_series(1, 2) n returning id, id_externo)
insert into g select id_externo, id from e;
insert into pub.edital_itens (edital_id, numero_item, descricao) select id, n, 'Item' from g, generate_series(1, 2) n where nome like 'PLAN-%';
insert into g select 'item' || i.numero_item, i.id from pub.edital_itens i join g on g.id = i.edital_id where g.nome = 'PLAN-1';

create function pg_temp.doc(p_letra text, p_tipo text, p_status text) returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into priv.documentos (empresa_id, tipo_id, descricao, sem_vencimento)
  select tests.empresa_id(p_letra), id, 'Agenda', true from pub.tipos_documento where slug = p_tipo returning id into v;
  insert into priv.documento_versoes (empresa_id, documento_id, versao, arquivo_chave, nome_original, status_arquivo)
  values (tests.empresa_id(p_letra), v, 1, 'k-' || v, 'agenda.xlsx', p_status);
  return v;
end $$;
insert into g values ('doc_a', pg_temp.doc('A', 'agenda_planilha', 'liberado')), ('doc_b', pg_temp.doc('B', 'agenda_planilha', 'liberado')),
  ('doc_q', pg_temp.doc('A', 'agenda_planilha', 'quarentena')), ('doc_t', pg_temp.doc('A', 'edital_manual', 'liberado'));

-- grants
select ok(not has_table_privilege('vv_api', 'priv.importacoes_agenda', 'insert, update, delete') and not has_table_privilege('vv_api', 'priv.importacao_agenda_linhas', 'insert, update, delete'), 'a API só lê; escreve por função');
select ok(not has_column_privilege('vv_worker', 'priv.importacoes_agenda', 'empresa_id', 'update') and not has_column_privilege('vv_worker', 'priv.importacoes_agenda', 'confirmada_em', 'update'), 'o worker não troca a empresa nem confirma');
select ok(not has_column_privilege('vv_worker', 'priv.importacao_agenda_linhas', 'dados', 'update'), 'o worker não altera o valor original da linha');
select ok(not has_function_privilege('vv_worker', 'priv.confirmar_importacao_agenda(uuid, uuid, jsonb)', 'execute'), 'o worker não confirma importação');

-- pedido
select tests.autenticar_como('so_ver');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_a')) $$, 'P0002', null, 'sem agenda/cadastrar não importa');
select tests.sair();
select tests.autenticar_como('sem_edital');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_a')) $$, 'P0002', null, 'sem ver editais não importa');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_a')) $$, 'P0002', null, 'B não importa na empresa de A');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('B'), (select id from g where nome = 'doc_a')) $$, 'P0002', null, 'B não usa o arquivo de A');
select tests.sair();
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_q')) $$, '22023', null, 'arquivo em quarentena é recusado');
select throws_ok($$ select priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_t')) $$, '22023', null, 'arquivo de outro tipo é recusado');
select lives_ok($$ insert into g select 'imp', priv.solicitar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'doc_a')) $$, 'A pede a importação');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"link_pncp": 0}') $$, '22023', null, 'não mapeia antes de o worker ler');
select tests.sair();
select is((select count(*)::int from ops.jobs where tipo = 'ler_importacao_agenda' and empresa_id = tests.empresa_id('A') and payload ->> 'importacao_id' = (select id::text from g where nome = 'imp')), 1, 'job de leitura na fila com a empresa');

-- o worker leu
update priv.importacoes_agenda set status = 'lida', colunas = '["Órgão","Edital","Item"]' where id = (select id from g where nome = 'imp');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 3}') $$, '22023', null, 'coluna que não existe');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "senha": 2}') $$, '22023', null, 'campo que não existe');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 0}') $$, '22023', null, 'mesma coluna em dois campos');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"numero_edital": 1}') $$, '22023', null, 'número sem órgão não identifica o edital');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '[]') $$, '22023', null, 'mapeamento tem de ser objeto');
select lives_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "modalidade": 2}') $$, 'A confirma o mapeamento');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, '22023', null, 'não confirma sem a prévia pronta');
select lives_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, 'prévia travada em calculando pode ser pedida de novo');
select tests.sair();

-- o worker classificou: edital sem abertura (com item), o mesmo edital com outro item, edital com abertura e uma inconsistente
insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados, resultado, edital_id, item_id, valores, motivos)
select tests.empresa_id('A'), (select id from g where nome = 'imp'), l.linha, '["x"]', l.resultado, (select id from g where nome = l.edital), (select id from g where nome = l.item), l.valores, l.motivos
  from (values (2, 'nova', 'PLAN-1', 'item1', '{"abertura":"2026-12-22T09:00:00-03:00","portal":"Portal X","marca":"M","valor_unitario":"1234.5","observacoes":"nota"}'::jsonb, '{}'::text[]),
               (3, 'nova', 'PLAN-1', 'item2', '{"marca":"N","observacoes":"do item 2"}'::jsonb, '{}'::text[]),
               (4, 'nova', 'PLAN-2', null, '{"abertura":"2027-01-01T09:00:00-03:00","portal":"Outro"}'::jsonb, '{}'::text[]),
               (5, 'inconsistente', null, null, '{}'::jsonb, '{edital não encontrado}'::text[])) l(linha, resultado, edital, item, valores, motivos);
update priv.importacoes_agenda set status = 'previa' where id = (select id from g where nome = 'imp');

select tests.autenticar_como('usuario_b');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, 'P0002', null, 'B não confirma a importação de A');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('B'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, 'P0002', null, 'nem pela própria empresa');
select throws_ok($$ select priv.mapear_importacao_agenda(tests.empresa_id('B'), (select id from g where nome = 'imp'), '{"link_pncp": 0}') $$, 'P0002', null, 'B não mapeia a importação de A');
select tests.sair();
-- entre a prévia e a confirmação alguém acompanhou o edital 2: a confirmação não mexe nele
insert into priv.acompanhamentos (empresa_id, edital_id, portal, data_abertura) values (tests.empresa_id('A'), (select id from g where nome = 'PLAN-2'), 'Conferido', timestamptz '2026-12-20 10:00-03');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"link_pncp": 0}') $$, '22023', null, 'prévia diferente da que a pessoa viu é recusada');
select is(priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}'), '{"lidas":4,"novas":0,"importadas":2,"duplicadas":1,"inconsistentes":1}'::jsonb, 'A confirma e recebe o resumo');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, '22023', null, 'não confirma duas vezes');
select tests.sair();

select results_eq($$ select portal, data_abertura, abertura_origem, abertura_confirmada, confiabilidade, observacoes from priv.acompanhamentos where empresa_id = tests.empresa_id('A') and edital_id = (select id from g where nome = 'PLAN-1') $$,
  $$ values ('Portal X'::text, timestamptz '2026-12-22 09:00-03', 'manual'::text, false, 'a_confirmar'::text, 'nota'::text) $$, 'abertura da planilha entra só onde o edital não tem, e a confirmar');
select results_eq($$ select portal, data_abertura from priv.acompanhamentos where empresa_id = tests.empresa_id('A') and edital_id = (select id from g where nome = 'PLAN-2') $$,
  $$ values ('Conferido'::text, timestamptz '2026-12-20 10:00-03') $$, 'o que já estava na agenda não muda');
select results_eq($$ select marca, valor_unitario, observacoes from priv.participacoes where empresa_id = tests.empresa_id('A') and item_id in (select id from g where nome in ('item1', 'item2')) order by marca $$,
  $$ values ('M'::text, 1234.5::numeric(18,4), null::text), ('N', null, 'do item 2') $$, 'um item por linha, com marca e valor');
select is((select count(*)::int from ops.jobs where tipo = 'calcular_prazos' and payload ->> 'acompanhamento_id' = (select id::text from priv.acompanhamentos where empresa_id = tests.empresa_id('A') and edital_id = (select id from g where nome = 'PLAN-1'))), 1, 'o cálculo de prazos foi pedido');
select is((select string_agg(resultado, ',' order by linha) from priv.importacao_agenda_linhas where importacao_id = (select id from g where nome = 'imp')), 'importada,importada,duplicada,inconsistente', 'o relatório guarda o destino de cada linha');
select is((select confirmada_por from priv.importacoes_agenda where id = (select id from g where nome = 'imp')), (select id from core.usuarios where email like 'usuario_a%'), 'fica registrado quem confirmou');

-- leitura
select tests.autenticar_como('so_ver');
select is((select count(*)::int from priv.importacoes_agenda) + (select count(*)::int from priv.importacao_agenda_linhas), 0, 'quem só vê a agenda não lê a planilha (pode ter custo e margem)');
select tests.sair();
select tests.autenticar_como('usuario_b');
select is((select count(*)::int from priv.importacoes_agenda) + (select count(*)::int from priv.importacao_agenda_linhas), 0, 'B não vê nada');
select tests.sair();
select is((select bool_or(new_data::text like '%Edital%') from audit.audit_log where table_name = 'importacoes_agenda'), false, 'texto do arquivo não vai para a auditoria');
-- item substituído depois da prévia
update priv.importacoes_agenda set status = 'previa', confirmada_em = null, confirmada_por = null where id = (select id from g where nome = 'imp');
insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados, resultado, edital_id, item_id, valores)
select tests.empresa_id('A'), (select id from g where nome = 'imp'), 6, '[]', 'nova', (select id from g where nome = 'PLAN-1'), (select id from g where nome = 'item1'), '{}';
update pub.edital_itens set versao_final = versao_inicial where id = (select id from g where nome = 'item1');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.confirmar_importacao_agenda(tests.empresa_id('A'), (select id from g where nome = 'imp'), '{"orgao": 0, "numero_edital": 1, "item": 2}') $$, '22023', null, 'item substituído depois da prévia não entra');
select tests.sair();
select throws_ok($$ insert into priv.importacao_agenda_linhas (empresa_id, importacao_id, linha, dados) values (tests.empresa_id('B'), (select id from g where nome = 'imp'), 99, '[]') $$, '23503', null, 'linha não aponta para importação de outra empresa');

select * from finish();
rollback;
