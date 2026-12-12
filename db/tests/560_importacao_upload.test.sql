-- Fase 04 · Q-13b: importação de edital por upload (spec 04 §13).
begin;
set local search_path = tap;
select plan(21);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['editais:visualizar']);
create temp table g (nome text primary key, id uuid);
grant all on g to public;

-- Arquivos fictícios: nome, empresa, tipo e status da versão.
create function pg_temp.arquivo(p_nome text, p_letra text, p_tipo text, p_status text)
returns void language plpgsql as $$
declare v_doc uuid;
begin
  insert into priv.documentos (empresa_id, tipo_id, descricao, sem_vencimento)
  values (tests.empresa_id(p_letra), (select id from pub.tipos_documento where slug = p_tipo), 'Arquivo ' || p_nome, true) returning id into v_doc;
  insert into priv.documento_versoes (empresa_id, documento_id, versao, arquivo_chave, nome_original, status_arquivo)
  values (tests.empresa_id(p_letra), v_doc, 1, 'k-' || p_nome, p_nome || '.pdf', p_status);
  insert into g values (p_nome, v_doc);
end;
$$;
select pg_temp.arquivo('ed_a', 'A', 'edital_manual', 'liberado');
select pg_temp.arquivo('ed_b', 'B', 'edital_manual', 'liberado');
select pg_temp.arquivo('quarentena_a', 'A', 'edital_manual', 'quarentena');
select pg_temp.arquivo('bloqueado_a', 'A', 'edital_manual', 'bloqueado');
select pg_temp.arquivo('privado_a', 'A', 'contrato_social', 'liberado');

create function pg_temp.pedir(p_doc text, p_cnpj text default '12.345.678/0001-95', p_uf text default 'PR', p_objeto text default 'Aquisição de veículos para a saúde',
  p_link text default 'https://prefeitura.exemplo.gov.br/edital/1')
returns uuid language sql as $$
  select priv.solicitar_importacao_arquivo(tests.empresa_id('A'), (select id from g where nome = p_doc), p_cnpj, 'Prefeitura de Exemplo', p_uf, 'Curitiba',
    '12/2026', p_objeto, '2026-12-20 10:00-03', p_link)
$$;

select tests.autenticar_como('usuario_a');
select lives_ok($$ insert into g select 'imp', pg_temp.pedir('ed_a') $$, 'pede a importação do arquivo liberado');
select throws_ok($$ select pg_temp.pedir('privado_a') $$, '22023', 'este arquivo não foi enviado como edital', 'documento privado de outro tipo não vira edital');
select throws_ok($$ select pg_temp.pedir('quarentena_a') $$, '22023', 'o arquivo ainda está em verificação (antivírus); tente de novo em instantes', 'arquivo em quarentena ainda não serve');
select throws_ok($$ select pg_temp.pedir('bloqueado_a') $$, '22023', 'o arquivo foi bloqueado na verificação ou ainda não foi enviado', 'arquivo bloqueado não serve');
select throws_ok($$ select pg_temp.pedir('ed_b') $$, 'P0002', null, 'arquivo de outra empresa: não encontrado');
select throws_ok($$ select pg_temp.pedir('ed_a', p_cnpj => '123') $$, '22023', 'CNPJ do órgão inválido', 'CNPJ inválido');
select throws_ok($$ select pg_temp.pedir('ed_a', p_uf => 'pr') $$, '22023', 'UF inválida', 'UF inválida');
select throws_ok($$ select pg_temp.pedir('ed_a', p_objeto => 'curto') $$, '22023', null, 'objeto curto demais');
select throws_ok($$ select pg_temp.pedir('ed_a', p_link => 'http://inseguro.exemplo') $$, '22023', 'link oficial inválido (use https)', 'link sem https');
select tests.sair();

select is((select dados ->> 'cnpj' || ':' || (dados ->> 'versao_id' is not null)::text from priv.importacoes where id = (select id from g where nome = 'imp')), '12345678000195:true',
  'guarda o CNPJ só com dígitos e a versão liberada');
select is((select count(*)::int from ops.jobs where tipo = 'importar_edital' and payload ->> 'importacao_id' = (select id::text from g where nome = 'imp')), 1, 'enfileira o job de importação');
select is((select ativa from ops.fontes where slug = 'manual'), false, 'a fonte manual nunca é coletada');
select ok(has_column_privilege('vv_worker', 'priv.documento_versoes', 'sha256', 'SELECT'), 'o worker lê o SHA-256 da versão para copiar o arquivo');

select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.pedir('ed_a') $$, 'P0002', null, 'B não importa pela empresa A');
select tests.sair();
select tests.autenticar_como('so_ver');
select throws_ok($$ select pg_temp.pedir('ed_a') $$, 'P0002', null, 'só visualizar não importa');
select tests.sair();

select throws_ok($$ insert into priv.importacoes (empresa_id, tipo) values (tests.empresa_id('A'), 'upload') $$, '23514', null, 'upload sem documento e dados é recusado');

select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.solicitar_importacao(tests.empresa_id('A'), 'upload', null, 'qualquer/chave') $$, '22023', null, 'upload pela função antiga (chave solta) é recusado');
select tests.sair();
select ok(not has_column_privilege('vv_worker', 'priv.importacoes', 'empresa_id', 'UPDATE') and has_column_privilege('vv_worker', 'priv.importacoes', 'status', 'UPDATE'),
  'o worker só muda o andamento do pedido');
select ok(exists (select 1 from pg_indexes where schemaname = 'pub' and indexname = 'edital_arquivos_enviado_uk'), 'arquivo enviado entra uma vez por edital');
select throws_ok($$ update priv.documentos set tipo_id = (select id from pub.tipos_documento where slug = 'edital_manual') where id = (select id from g where nome = 'privado_a') $$,
  '22023', null, 'documento privado não vira edital pela troca de tipo (seria publicado)');
select throws_ok($$ update priv.documentos set tipo_id = (select id from pub.tipos_documento where slug = 'contrato_social') where id = (select id from g where nome = 'ed_a') $$,
  '22023', null, 'edital enviado não muda de tipo');
select * from finish();
rollback;
