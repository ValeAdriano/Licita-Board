-- Fase 09 · 9.3/10.4: modo sessão. Marcos por função, prazo de intenção, correção, aviso imediato, "não vamos recorrer", A x B.
begin;
set local search_path = tap;
select plan(68);

select tests.criar_empresas_ab();
select tests.criar_usuario('operador');
select tests.vincular('operador', 'A', 'OPERADOR', array['agenda:visualizar', 'agenda:editar']);
select tests.criar_usuario('leitor');
select tests.vincular('leitor', 'A', 'OPERADOR', array['agenda:visualizar']);
select tests.criar_usuario('juridico');
select tests.vincular('juridico', 'A', 'JURIDICO', array['agenda:visualizar', 'juridico:visualizar', 'juridico:elaborar_peca']);
select tests.cena_analise();
create temp table g (nome text primary key, id uuid);
grant all on g to public;
create temp table n (antes int);  -- alertas antes de um passo
grant all on n to public;
insert into g select 'ac_' || lower(l), a.id from unnest(array['A', 'B']) l join priv.acompanhamentos a on a.empresa_id = tests.empresa_id(l);
insert into g select 'part_' || lower(l), p.id from unnest(array['A', 'B']) l join priv.participacoes p on p.empresa_id = tests.empresa_id(l);

create function pg_temp.id(p_nome text) returns uuid language sql as $$ select id from g where nome = p_nome $$;
-- p_ha: minutos atrás
create function pg_temp.marco(p_marco text, p_ha int, p_duracao int default null, p_letra text default 'A', p_ac text default 'ac_a', p_substitui uuid default null, p_part uuid default null,
                              p_class int default null, p_cnpj text default null, p_prazo uuid default null) returns uuid language sql as $$
  select priv.registrar_marco_sessao(tests.empresa_id(p_letra), case when p_substitui is null then pg_temp.id(p_ac) end, case when p_substitui is null then p_marco end,
                                     now() - make_interval(mins => p_ha), p_part, p_duracao, p_class, p_cnpj, null, null, p_substitui, p_prazo) $$;
create function pg_temp.resultado(p_res text, p_motivo text) returns uuid language sql as $$
  select priv.registrar_resultado(tests.empresa_id('A'), pg_temp.id('part_a'), p_res, null, null, null, null, null, null, null, p_motivo, null, now()) $$;
create function pg_temp.evento(p_tipo text) returns text language sql security definer as $$
  select status from priv.agenda_eventos where acompanhamento_id = (select id from g where nome = 'ac_a') and tipo = p_tipo $$;
create function pg_temp.alertas() returns int language sql security definer as $$ select count(*)::int from ops.jobs where tipo = 'alerta_sessao' and empresa_id = tests.empresa_id('A') $$;
grant execute on all functions in schema pg_temp to public;

select ok(not has_table_privilege('vv_api', 'priv.sessao_marcos', 'insert, update, delete'), 'a API só lê; escreve por função');
select ok(not has_table_privilege('vv_worker', 'priv.sessao_marcos', 'insert, update, delete'), 'o worker também só lê');

-- sem sessão aberta: resultado desfavorável só lança o evento (comportamento anterior)
select tests.autenticar_como('operador');
select lives_ok($$ select pg_temp.resultado('perdida', 'preço maior que o da vencedora') $$, 'registra a perda sem sessão aberta');
select is(pg_temp.alertas(), 0, 'sem sessão aberta não há alerta imediato');
select is(pg_temp.evento('intencao_recurso'), 'sugerido', 'mas o evento da agenda existe');

-- abrir
select throws_ok($$ select pg_temp.marco('lances_encerrados', 0) $$, '22023', null, 'marco sem sessão aberta é recusado');
select is(priv.sessao_atual(tests.empresa_id('A'), pg_temp.id('ac_a')), null, 'não há sessão');
select lives_ok($$ insert into g select 'aberta', pg_temp.marco('sessao_aberta', 120) $$, 'abre a sessão');
select is(priv.sessao_atual(tests.empresa_id('A'), pg_temp.id('ac_a')), pg_temp.id('aberta'), 'a sessão está em andamento');
select throws_ok($$ select pg_temp.marco('sessao_aberta', 0) $$, '22023', null, 'não abre duas vezes');
select throws_ok($$ select pg_temp.marco('sessao_encerrada', 180) $$, '22023', null, 'encerramento antes da abertura é recusado');
select throws_ok($$ select pg_temp.marco('lances_encerrados', -5) $$, '22023', null, 'horário no futuro é recusado');
select throws_ok($$ select pg_temp.marco('lances_encerrados', 1500) $$, '22023', null, 'mais de 24 h atrás também');
select throws_ok($$ select pg_temp.marco('lances_encerrados', 0, 10) $$, '23514', null, 'duração só no prazo de intenção');
select throws_ok($$ select pg_temp.marco('prazo_intencao_aberto', 0, 1441) $$, '23514', null, 'duração de no máximo um dia');
select throws_ok($$ select pg_temp.marco('arrematante_definido', 0, p_cnpj => '11222333000100') $$, '22023', null, 'CNPJ inválido');
select throws_ok($$ select pg_temp.marco('arrematante_definido', 0, p_part => pg_temp.id('part_b')) $$, 'P0002', null, 'item de outra empresa não entra');
select lives_ok($$ select pg_temp.marco('arrematante_definido', 60, p_part => pg_temp.id('part_a'), p_class => 2, p_cnpj => '11.222.333/0001-81') $$, 'arrematante com CNPJ formatado');
select is(pg_temp.alertas(), 0, 'esses marcos não alertam');

-- resultado com sessão aberta
select lives_ok($$ select pg_temp.resultado('inabilitada', 'certidão vencida na habilitação') $$, 'inabilitação durante a sessão');
select is(pg_temp.alertas(), 1, 'avisa na hora');
select lives_ok($$ select pg_temp.resultado('perdida', 'corrigindo o motivo do registro') $$, 'corrigir o resultado...');
select is(pg_temp.alertas(), 1, '...não avisa de novo na mesma sessão');

-- prazo de intenção
select lives_ok($$ insert into g select 'prazo', pg_temp.marco('prazo_intencao_aberto', 5, 30) $$, 'prazo de 30 minutos aberto há 5');
select is((select prazo_fim from priv.sessao_marcos where id = pg_temp.id('prazo')), now() + interval '25 minutes', 'termina em 25 minutos');
select is((select base_data from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso'), now() + interval '25 minutes', 'a agenda recebe o fim do prazo');
select is(pg_temp.alertas(), 2, 'e o alerta sai');
select lives_ok($$ select pg_temp.resultado('perdida', 'corrigindo o motivo outra vez') $$, 'registrar o resultado com o prazo correndo...');
select is((select base_data from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso'), now() + interval '25 minutes', '...não encurta o prazo');
select lives_ok($$ insert into g select 'prazo2', pg_temp.marco(null, 5, 10, p_substitui => pg_temp.id('prazo')) $$, 'corrige a duração');
select is(pg_temp.alertas(), 3, 'prazo diferente avisa de novo');
select throws_ok($$ select pg_temp.marco(null, 5, 10, p_substitui => pg_temp.id('prazo')) $$, '22023', null, 'o marco já corrigido não é corrigido de novo');
select is((select count(*)::int from priv.sessao_marcos where marco = 'prazo_intencao_aberto'), 2, 'o anterior fica no histórico');

-- não vamos recorrer
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'sem chance de reverter') $$, 'P0002', null, 'quem opera não decide pelo jurídico');
select tests.sair();
select tests.autenticar_como('juridico');
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'sem chance de reverter') $$, '22023', null, 'com prazo correndo, precisa dizer qual');
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'sem chance de reverter', pg_temp.id('prazo')) $$, '22023', null, 'o prazo já corrigido não vale');
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'não', pg_temp.id('prazo2')) $$, '22023', null, 'exige justificativa');
select lives_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'sem chance de reverter', pg_temp.id('prazo2')) $$, 'o jurídico descarta');
select is(pg_temp.evento('intencao_recurso'), 'dispensado', 'o evento fica dispensado');
select tests.sair();

-- corrigir um prazo já decidido não o reabre nem avisa
select tests.autenticar_como('operador');
insert into n select pg_temp.alertas();
insert into g select 'prazo3', pg_temp.marco(null, 5, 45, p_substitui => pg_temp.id('prazo2'));
select results_eq($$ select pg_temp.evento('intencao_recurso'), pg_temp.alertas(), count(*)::int from priv.prazos_intencao(tests.empresa_id('A'), pg_temp.id('ac_a')) $$,
                  $$ select 'dispensado'::text, antes, 0 from n $$, 'prazo decidido e corrigido continua decidido, sem aviso');
select tests.sair();

-- concluir pela agenda decide o prazo; corrigir o marco depois não o ressuscita; desfazer a conclusão o devolve
select tests.autenticar_como('operador');
insert into g select 'agenda', pg_temp.marco('prazo_intencao_aberto', 0, 15);
select tests.sair();
create function pg_temp.pela_agenda(p_status text) returns void language sql as $$
  insert into priv.agenda_evento_historico (empresa_id, evento_id, em, campo, antes, depois, motivo)
  select empresa_id, id, clock_timestamp(), 'status', status, p_status, 'mudança feita na tela da agenda' from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso';
  update priv.agenda_eventos set status = p_status where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso' $$;
select pg_temp.pela_agenda('dispensado');
select tests.autenticar_como('operador');
insert into g select 'agenda2', pg_temp.marco(null, 0, 18, p_substitui => pg_temp.id('agenda'));
select is_empty($$ select 1 from priv.prazos_intencao(tests.empresa_id('A'), pg_temp.id('ac_a')) $$, 'prazo concluído pela agenda e depois corrigido continua decidido');
select tests.sair();
select pg_temp.pela_agenda('sugerido');
select results_eq($$ select id from priv.prazos_intencao(tests.empresa_id('A'), pg_temp.id('ac_a')) $$, $$ values (pg_temp.id('agenda2')) $$, 'desfazer a conclusão devolve o prazo');
select pg_temp.pela_agenda('dispensado');

-- dois prazos ao mesmo tempo: o novo reabre o evento, tira o ajuste manual e não encurta o que corre; cada decisão encerra um só
update priv.agenda_eventos set origem_prazo = 'manual', data_limite_legal = now() - interval '1 day' where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso';
select tests.autenticar_como('operador');
insert into g select 'longo', pg_temp.marco('prazo_intencao_aberto', 0, 20, p_part => pg_temp.id('part_a'));
insert into g select 'curto', pg_temp.marco('prazo_intencao_aberto', 0, 5);
select results_eq($$ select status, base_data, data_limite_legal, origem_prazo from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso' $$,
                  $$ values ('sugerido'::text, now() + interval '20 minutes', null::timestamptz, 'regra'::text) $$, 'prazo novo volta a pedir decisão, sem o limite antigo e sem encurtar o que corre');
select results_eq($$ select id from priv.prazos_intencao(tests.empresa_id('A'), pg_temp.id('ac_a')) $$, $$ values (pg_temp.id('curto')), (pg_temp.id('longo')) $$, 'os dois aparecem, o que termina antes primeiro');
insert into g select 'curto2', pg_temp.marco(null, 0, 6, p_substitui => pg_temp.id('curto'));
select is((select base_data from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso'), now() + interval '20 minutes', 'corrigir um prazo não encurta o outro');
select throws_ok($$ select pg_temp.marco('intencao_manifestada', 0) $$, '22023', null, 'manifestar também diz qual prazo');
select lives_ok($$ select pg_temp.marco('intencao_manifestada', 0, p_prazo => pg_temp.id('longo')) $$, 'intenção manifestada no portal');
select results_eq($$ select pg_temp.evento('intencao_recurso'), pg_temp.evento('razoes_recurso') $$, $$ values ('sugerido'::text, 'sugerido'::text) $$, 'abre o prazo das razões, mas o outro item ainda pede decisão');
select tests.sair();
select tests.autenticar_como('juridico');
select lives_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'neste item não vale a pena', pg_temp.id('curto2')) $$, 'o jurídico descarta o segundo');
select is(pg_temp.evento('intencao_recurso'), 'protocolado', 'sem outro prazo, vale a intenção manifestada');
select tests.sair();
select throws_ok($$ insert into priv.sessao_marcos (empresa_id, acompanhamento_id, marco, prazo_id) values (tests.empresa_id('A'), pg_temp.id('ac_a'), 'lances_encerrados', pg_temp.id('longo')) $$,
                 '23514', null, 'só decisão aponta para um prazo');

-- resultado desfavorável novo, com a sessão aberta, reabre o que já estava concluído; prazo perdido volta se a correção o estende
select tests.autenticar_como('operador');
select throws_ok($$ select pg_temp.marco('intencao_dispensada', 0) $$, '22023', null, 'quem opera não registra "não vamos recorrer" como marco');
select pg_temp.resultado('perdida', 'corrigindo o motivo de novo');
select is(pg_temp.evento('intencao_recurso'), 'protocolado', 'corrigir um resultado já desfavorável não reabre');
select pg_temp.resultado('homologada', null);
select pg_temp.resultado('desclassificada', 'proposta recusada na sessão');
select is(pg_temp.evento('intencao_recurso'), 'sugerido', 'desfavorável novo reabre');
insert into g select 'vencido', pg_temp.marco('prazo_intencao_aberto', 30, 10);
select tests.sair();
update priv.agenda_eventos set status = 'prazo_perdido' where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso';
select tests.autenticar_como('operador');
insert into g select 'vencido2', pg_temp.marco(null, 30, 60, p_substitui => pg_temp.id('vencido'));
select is(pg_temp.evento('intencao_recurso'), 'sugerido', 'correção que estende o prazo tira o "prazo perdido"');
insert into g select 'vencido3', priv.registrar_marco_sessao(tests.empresa_id('A'), null, null, null, null, 60, null, null, null, null, pg_temp.id('vencido2'));
select is((select ocorrido_em from priv.sessao_marcos where id = pg_temp.id('vencido3')),
          now() - interval '30 minutes', 'corrigir sem dizer a hora mantém a do marco');
select pg_temp.marco('intencao_manifestada', 0, p_prazo => (select id from priv.prazos_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'))));
select throws_ok($$ select pg_temp.marco('prazo_intencao_aberto', 0, n) from generate_series(1, 20) n $$, '54000', null, 'prazos em série têm teto: cada um avisa várias pessoas');
select lives_ok($$ select pg_temp.marco('sessao_encerrada', 0) $$, 'encerra');
select is(priv.sessao_atual(tests.empresa_id('A'), pg_temp.id('ac_a')), null, 'sessão encerrada');
select tests.sair();
select tests.autenticar_como('juridico');
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('A'), pg_temp.id('ac_a'), 'mudamos de ideia depois') $$, '22023', null, 'intenção já manifestada não se descarta');
select tests.sair();

-- a tela da agenda não é atalho: dispensar a intenção pede a mesma permissão do modo sessão; os outros status seguem com agenda/editar
create function pg_temp.pela_tela(p_status text) returns void language sql as $$
  select priv.mudar_status_evento(tests.empresa_id('A'), (select id from priv.agenda_eventos where acompanhamento_id = pg_temp.id('ac_a') and tipo = 'intencao_recurso'), p_status, 'decisão registrada na agenda') $$;
select tests.autenticar_como('operador');
select throws_ok($$ select pg_temp.pela_tela('dispensado') $$, '42501', null, 'quem só edita a agenda não dispensa a intenção de recurso');
select lives_ok($$ select pg_temp.pela_tela('em_elaboracao') $$, 'mas muda os outros status');
select tests.sair();
select tests.autenticar_como('usuario_a');
select lives_ok($$ select pg_temp.pela_tela('dispensado') $$, 'quem elabora peça e edita a agenda dispensa');
select tests.sair();

-- permissão e A x B
select tests.autenticar_como('leitor');
select throws_ok($$ select pg_temp.marco('sessao_aberta', 0) $$, 'P0002', null, 'só leitura não registra');
select tests.sair();
select tests.autenticar_como('usuario_b');
select throws_ok($$ select pg_temp.marco('sessao_aberta', 0) $$, 'P0002', null, 'B não registra na empresa de A');
select throws_ok($$ select pg_temp.marco('sessao_aberta', 0, p_letra => 'B') $$, 'P0002', null, 'nem usa o acompanhamento de A');
select throws_ok($$ select pg_temp.marco(null, 0, p_letra => 'B', p_substitui => pg_temp.id('prazo2')) $$, 'P0002', null, 'nem corrige o marco de A');
select throws_ok($$ select priv.descartar_intencao(tests.empresa_id('B'), pg_temp.id('ac_a'), 'tentando de fora da empresa') $$, 'P0002', null, 'nem descarta');
select tests.sair();

select * from finish();
rollback;
