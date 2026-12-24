-- Q-67 · download de proposta, declaração e peça final: permissão do módulo, só o que tem arquivo, e fica registrado quem baixou.
begin;
set local search_path = tap;
select plan(15);

select tests.criar_empresas_ab();
select tests.criar_usuario('propostas');
select tests.vincular('propostas', 'A', 'OPERADOR', array['propostas:visualizar']);
select tests.criar_usuario('juridico');
select tests.vincular('juridico', 'A', 'JURIDICO', array['juridico:visualizar']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
with n as (insert into priv.propostas (empresa_id, acompanhamento_id, versao, status, conteudo, total, arquivo_chave, arquivo_sha256) values (tests.empresa_id('A'), (select id from g where nome = 'ac'), 3, 'final', '[]', 0, 'p.docx', repeat('a', 64)) returning id) insert into g select 'proposta', id from n;
with n as (insert into priv.propostas (empresa_id, acompanhamento_id, versao, conteudo, total) values (tests.empresa_id('A'), (select id from g where nome = 'ac'), 4, '[]', 0) returning id) insert into g select 'rascunho', id from n;
with n as (insert into priv.pecas (empresa_id, acompanhamento_id, tipo, titulo, status, arquivo_chave, arquivo_sha256, gerado_em, arquivo_pdf_chave, arquivo_pdf_sha256) values (tests.empresa_id('A'), (select id from g where nome = 'ac'), 'recurso', 'Recurso', 'final', 'r.docx', repeat('b', 64), now(), 'r.pdf', repeat('b', 64)) returning id) insert into g select 'peca', id from n;
create function pg_temp.baixar(p_letra text, p_tipo text, p_nome text, p_formato text) returns text language sql as $$
  select chave || ' ' || nome from priv.registrar_download_gerado(tests.empresa_id(p_letra), p_tipo, (select id from g where nome = p_nome), p_formato) $$;
grant execute on function pg_temp.baixar(text, text, text, text) to public;

select ok(not has_table_privilege('vv_api', 'priv.arquivo_downloads', 'insert, update, delete'), 'a API só lê; grava pela função');

select tests.autenticar_como('propostas');
select is(pg_temp.baixar('A', 'proposta', 'proposta', 'docx'), 'p.docx proposta-v3', 'devolve a chave e o nome do arquivo');
select throws_ok($$ select pg_temp.baixar('A', 'proposta', 'proposta', 'pdf') $$, 'P0002', null, 'sem PDF ainda: não encontrado');
select throws_ok($$ select pg_temp.baixar('A', 'proposta', 'proposta', 'odt') $$, '23514', null, 'formato fora dos dois é recusado');
select throws_ok($$ select pg_temp.baixar('A', 'proposta', 'rascunho', 'docx') $$, 'P0002', null, 'rascunho não tem arquivo');
select throws_ok($$ select pg_temp.baixar('A', 'declaracao', 'proposta', 'docx') $$, 'P0002', null, 'o tipo não troca a tabela');
select throws_ok($$ select pg_temp.baixar('A', 'outro', 'proposta', 'docx') $$, 'P0002', null, 'tipo desconhecido: não encontrado');
select throws_ok($$ select pg_temp.baixar('A', 'peca', 'peca', 'docx') $$, 'P0002', null, 'quem só vê propostas não baixa peça');
select is((select count(*)::int from priv.arquivo_downloads), 0, 'quem não vê auditoria não lê os registros');
select tests.sair();
select tests.autenticar_como('juridico');
select is(pg_temp.baixar('A', 'peca', 'peca', 'pdf'), 'r.pdf recurso', 'o jurídico baixa a peça');
select throws_ok($$ select pg_temp.baixar('A', 'proposta', 'proposta', 'docx') $$, 'P0002', null, 'mas não a proposta');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.baixar('A', 'proposta', 'proposta', 'docx') $$, 'P0002', null, 'B não baixa de A');
select throws_ok($$ select pg_temp.baixar('B', 'proposta', 'proposta', 'docx') $$, 'P0002', null, 'nem pela própria empresa');
select tests.sair();
select results_eq($$ select tipo, formato, usuario_id from priv.arquivo_downloads order by em, id $$,
                  $$ values ('proposta'::text, 'docx'::text, tests.usuario_id('propostas')), ('peca', 'pdf', tests.usuario_id('juridico')) $$, 'só o que foi entregue fica registrado, com quem baixou');
select is((select count(*)::int from audit.audit_log where table_name = 'arquivo_downloads' and empresa_id = tests.empresa_id('A')), 2, 'e aparece na auditoria da empresa');
select * from finish();
rollback;
