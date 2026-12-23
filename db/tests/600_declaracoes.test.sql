-- Fase 08 §8 · declarações: texto colado pela pessoa, dados preenchidos pelo sistema, pendência impede aprovar, final imutável, A x B.
begin;
set local search_path = tap;
select plan(35);

select tests.criar_empresas_ab();
select tests.criar_usuario('so_editar');
select tests.vincular('so_editar', 'A', 'OPERADOR', array['propostas:visualizar', 'propostas:cadastrar', 'propostas:editar']);
select tests.criar_usuario('so_ver');
select tests.vincular('so_ver', 'A', 'OPERADOR', array['propostas:visualizar']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
create temp table env as select
  '{"v":1,"dek":"AwMDAwMDAwMDAwMDWs7ANpmNfrFp5lKrYrYW7a/+lBPp+qmFUh025GzZztjAjAvOQqnWWi0Gbe39S6cx","iv":"AgICAgICAgICAgIC","ct":"ZL6oPy96sZSrjNmwOcqy3s2bpYqYxRwVPyjJbhwB7BFbac+93VU="}'::jsonb as e;
insert into core.representantes (empresa_id, tipo, nome, cpf_cifrado, cpf_mascara, cpf_hash, cargo)
select tests.empresa_id('A'), 'SOCIO_ADMINISTRADOR', 'Ana Sócia', e, '•••••••2725', repeat('a', 64), 'Sócia' from env;
insert into core.representantes (empresa_id, tipo, nome, cpf_cifrado, cpf_mascara, cpf_hash)
select tests.empresa_id('B'), 'SOCIO_ADMINISTRADOR', 'Rep de B', e, '•••••••0001', repeat('b', 64) from env;
insert into g select 'ac', id from priv.acompanhamentos where empresa_id = tests.empresa_id('A');
insert into g select 'ac_b', id from priv.acompanhamentos where empresa_id = tests.empresa_id('B');
insert into g select 'rep', id from core.representantes where empresa_id = tests.empresa_id('A');
insert into g select 'rep_b', id from core.representantes where empresa_id = tests.empresa_id('B');
update pub.editais set numero_edital = '7/2026' where id_externo = 'AN-1';

-- =============================================================== rascunho e preenchimento
select tests.autenticar_como('so_editar');
select lives_ok($$ insert into g select 'd1', priv.salvar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'), null, 'Declaração do anexo IV',
  'A empresa {{ empresa }}, CNPJ {{cnpj}}, por {{representante}} ({{cargo}}), declara ao {{orgao}}, edital {{edital}}, que {{inventado}}.', 'Anexo IV, p. 32', null, null) $$, 'quem cadastra cria o rascunho');
select ok((select not pendencias && array['falta preencher: representante', 'falta preencher: cargo'] and pendencias @> array['campo desconhecido no texto: {{inventado}}', 'falta preencher: local', 'escolha quem assina']
             from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), 'campo desconhecido, dado faltando e assinante viram pendência, sem repetir a falta de quem assina');
select ok((select texto like '%{{inventado}}%' from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), 'o campo desconhecido continua visível no texto');
select throws_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'), null, 'Título', 'Texto com dez letras', null, (select id from g where nome = 'rep_b'), null) $$, '22023', null, 'representante de outra empresa é recusado');
select throws_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'), null, 'Título', 'curto', null, null, null) $$, '23514', null, 'texto curto demais é recusado');
select throws_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac_b'), null, 'Título', 'Texto com dez letras', null, null, null) $$, 'P0002', null, 'acompanhamento de outra empresa não existe');
select lives_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), null, (select id from g where nome = 'd1'), 'Declaração do anexo IV',
  'A empresa {{ empresa }}, CNPJ {{cnpj}}, por {{representante}} ({{cargo}}), declara ao {{orgao}}, edital {{edital}}, que cumpre o exigido.', 'Anexo IV, p. 32', (select id from g where nome = 'rep'), 'Curitiba') $$, 'edita o rascunho');
select is((select pendencias from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))),
  array['quem assina não tem poder válido para assinar declarações na data da sessão'], 'sem o poder de assinar declarações continua pendente');
select tests.sair();

select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), (select versao from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), (select tests.step_up('usuario_a', 'proposta_final'))) $$, '22023', null, 'com pendência não aprova');
select tests.sair();
insert into core.representante_poderes (representante_id, empresa_id, poder) select id, tests.empresa_id('A'), 'assinar_declaracoes' from g where nome = 'rep';

select tests.autenticar_como('so_editar');
select is((select pendencias from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), '{}'::text[], 'tudo preenchido: sem pendência');
select ok((select texto like '%por Ana Sócia (Sócia), declara ao Órgão Fictício, edital 7/2026, que cumpre%' and texto like E'%Curitiba, % de % de 20__.\n%\nAna Sócia · Sócia\n%· CNPJ __.___.___/____-__' and texto not like '%{{%'
             from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), 'os dados entram no texto e o local e a data vão ao fim');
select throws_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), (select versao from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), null) $$, 'P0002', null, 'sem propostas/aprovar não aprova');
select tests.sair();
select tests.autenticar_como('so_ver');
select throws_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'ac'), null, 'Título', 'Texto com dez letras', null, null, null) $$, 'P0002', null, 'quem só vê não cria');
select throws_ok($$ select priv.excluir_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1')) $$, 'P0002', null, 'quem só vê não exclui');
select tests.sair();

-- =============================================================== aprovação, documento e final
-- segunda reautenticação (outra verificação do autenticador), para aprovar de novo depois de devolver
insert into core.step_up_tokens (usuario_id, escopo, sessao_id, mfa_em, expira_em)
values (tests.usuario_id('usuario_a'), 'proposta_final', tests.sessao_id('usuario_a'), now() - interval '1 second', now() + interval '5 minutes');
insert into g select 'token2', id from core.step_up_tokens where usuario_id = tests.usuario_id('usuario_a') and mfa_em = now() - interval '1 second';
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), (select versao from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), null) $$, '42501', null, 'aprovar pede reautenticação');
select throws_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), repeat('0', 32), (select id from g where nome = 'token2')) $$, '22023', null, 'texto diferente do que a pessoa leu não é aprovado');
select tests.sair();
update pub.editais set objeto = 'Compra de {{cnpj}} e {{xyz}}' where id_externo = 'AN-1';
insert into priv.declaracoes (empresa_id, acompanhamento_id, titulo, texto) values (tests.empresa_id('A'), (select id from g where nome = 'ac'), 'Chaves', E'Objeto: {{objeto}}, de {{cnpj}}.\n _______ \nAssinatura'), (tests.empresa_id('A'), (select id from g where nome = 'ac'), 'Solta', 'Da empresa { {cnpj} }, CPF nº ________, e mais');
insert into g select lower(titulo), id from priv.declaracoes where titulo in ('Chaves', 'Solta');
select tests.autenticar_como('usuario_a');
select ok((select texto like E'Objeto: Compra de ((cnpj)) e ((xyz)), de __.___.___/____-__.\n%Assinatura%'
    and texto not like '%{{representante}}%' and pendencias = array['falta preencher: local', 'escolha quem assina'] from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'chaves'))), 'chaves vindas do edital não viram campo, e quem já tem linha de assinatura não ganha outra');
select ok((select 'há chave solta no texto: use {{campo}}' = any (pendencias) and texto like '%{{representante}}%' from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'solta'))), 'chave solta vira pendência, e lacuna no meio do texto não tira o bloco de assinatura');
select tests.sair();
delete from priv.declaracoes where titulo in ('Chaves', 'Solta');
select tests.autenticar_como('usuario_a');
select lives_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), (select versao from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), (select tests.step_up('usuario_a', 'proposta_final'))) $$, 'aprova com reautenticação');
select throws_ok($$ select priv.salvar_declaracao(tests.empresa_id('A'), null, (select id from g where nome = 'd1'), 'Outro', 'Texto com dez letras', null, null, null) $$, '22023', null, 'aprovada não se edita');
select lives_ok($$ select priv.devolver_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1')) $$, 'devolve enquanto o documento não saiu');
select is((select status || coalesce(texto_final, '') from priv.declaracoes where id = (select id from g where nome = 'd1')), 'rascunho', 'devolver descongela o texto');
select lives_ok($$ select priv.aprovar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'), (select versao from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), (select id from g where nome = 'token2')) $$, 'aprova de novo');
select tests.sair();
select is((select count(*)::int from ops.jobs where tipo = 'gerar_declaracao' and empresa_id = tests.empresa_id('A')), 2, 'cada aprovação pede um documento ao worker');

update pub.orgaos set razao_social = 'Órgão Renomeado' where cnpj = '11222333000181';
select tests.autenticar_como('so_ver');
select ok((select texto like '%Órgão Fictício%' from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1'))), 'depois de aprovada o texto não muda com o cadastro');
select tests.sair();

set local role vv_worker;
select lives_ok($$ update priv.declaracoes set status = 'final', arquivo_chave = 'declaracoes/x.docx', arquivo_sha256 = repeat('a', 64), gerado_em = now() where status = 'aprovada' $$, 'o worker grava o documento');
select throws_ok($$ update priv.declaracoes set texto_final = 'x' $$, '42501', null, 'o worker não muda o texto');
reset role;
select throws_ok($$ update priv.declaracoes set titulo = 'Outro' where id = (select id from g where nome = 'd1') $$, '42501', null, 'a final é imutável');
select tests.autenticar_como('usuario_a');
select throws_ok($$ select priv.excluir_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1')) $$, '22023', null, 'final não se exclui');
select lives_ok($$ insert into g select 'd2', priv.duplicar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1')) $$, 'a final serve de base para outra');
select ok((select status = 'rascunho' and texto like '%{{cnpj}}%' and origem = 'Anexo IV, p. 32' from priv.declaracoes where id = (select id from g where nome = 'd2')), 'a cópia nasce rascunho, com os campos e a origem');
select lives_ok($$ select priv.excluir_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd2')) $$, 'rascunho se exclui');
select tests.sair();

select ok((select count(*) > 0 and bool_and(new_data ->> 'texto' = '[redigido]' and coalesce(new_data ->> 'texto_final', '[redigido]') = '[redigido]') from audit.audit_log where record_id = (select id from g where nome = 'd1')), 'o texto da declaração não vai para a auditoria');

-- =============================================================== A x B
select tests.autenticar_como('usuario_b');
select is_empty($$ select * from priv.montar_declaracao(tests.empresa_id('A'), (select id from g where nome = 'd1')) $$, 'B não lê o texto de A');
select throws_ok($$ select priv.duplicar_declaracao(tests.empresa_id('B'), (select id from g where nome = 'd1')) $$, 'P0002', null, 'B não copia a declaração de A');
select * from finish();
rollback;
