-- Q-68 · trechos literais do edital que falam em declaração: só do edital acompanhado, só do texto vigente, com arquivo e página.
begin;
set local search_path = tap;
select plan(9);

select tests.criar_empresas_ab();
select tests.criar_usuario('propostas');
select tests.vincular('propostas', 'A', 'OPERADOR', array['propostas:visualizar']);
select tests.criar_usuario('sem_modulo');
select tests.vincular('sem_modulo', 'A', 'OPERADOR', array['juridico:visualizar']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
insert into g select 'ed', edital_id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
delete from pub.trechos where edital_id = (select id from g where nome = 'ed');

select tests.autenticar_como('propostas');
select results_eq($$ select lido, trechos from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac')) $$, $$ values (false, '[]'::jsonb) $$, 'edital sem texto: diz que não foi lido, e não que não pede declaração');
select tests.sair();

with f as (insert into pub.edital_arquivos (edital_id, tipo, titulo, url_origem, status_arquivo) select id, x.tipo, x.titulo, 'https://exemplo.gov.br/' || x.titulo, x.status
  from g, (values ('anexo', 'Anexos.pdf', 'liberado'), ('edital', 'Edital.pdf', 'liberado'), ('anexo', 'Velho.pdf', 'bloqueado')) x (tipo, titulo, status) where g.nome = 'ed' returning id, titulo)
insert into g select titulo, id from f;
insert into pub.trechos (edital_id, arquivo_id, pagina, ordem, texto)
select (select id from g where nome = 'ed'), (select id from g where nome = x.arquivo), x.pagina, x.ordem, x.texto from (values
  ('Anexos.pdf', 32, 4, E'ANEXO IV\nMODELO DE DECLARAÇÃO DE INEXISTÊNCIA DE FATO IMPEDITIVO\nA empresa declara, sob as penas da lei'),
  ('Edital.pdf', 9, 2, E'8.1 Habilitação\n8.2 As Declarações do Anexo IV devem ser assinadas.'),
  ('Velho.pdf', 1, 1, 'Declaração do arquivo bloqueado')) x (arquivo, pagina, ordem, texto);

select tests.autenticar_como('propostas');
select is((select trechos from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'))),
  '[{"arquivo": "Edital.pdf", "pagina": 9, "texto": "8.2 As Declarações do Anexo IV devem ser assinadas."}, {"arquivo": "Anexos.pdf", "pagina": 32, "texto": "MODELO DE DECLARAÇÃO DE INEXISTÊNCIA DE FATO IMPEDITIVO"}]'::jsonb,
  'só as linhas que citam declaração, literais, o edital primeiro; maiúscula com cedilha também; arquivo bloqueado não');
select ok((select lido from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'))), 'texto lido');
select throws_ok($$ select * from priv.trechos_declaracao(tests.empresa_id('A'), core.uuid_v7()) $$, 'P0002', null, 'acompanhamento inexistente');
select tests.sair();
select tests.autenticar_como('sem_modulo');
select throws_ok($$ select * from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac')) $$, 'P0002', null, 'exige ver propostas');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select * from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac')) $$, 'P0002', null, 'B não lê pela empresa A');
select throws_ok($$ select * from priv.trechos_declaracao(tests.empresa_id('B'), (select id from g where nome = 'ac')) $$, 'P0002', null, 'nem pela própria');
select tests.sair();
update pub.edital_arquivos set retirado_na_versao = 2 where edital_id = (select id from g where nome = 'ed') and titulo = 'Anexos.pdf';
select tests.autenticar_como('propostas');
select is((select jsonb_array_length(trechos) from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'))), 1, 'arquivo retirado por retificação sai');
select tests.sair();
update priv.acompanhamentos set deleted_at = now() where id = (select id from g where nome = 'ac');
select tests.autenticar_como('propostas');
select throws_ok($$ select * from priv.trechos_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac')) $$, 'P0002', null, 'acompanhamento arquivado');
select tests.sair();
select * from finish();
rollback;
