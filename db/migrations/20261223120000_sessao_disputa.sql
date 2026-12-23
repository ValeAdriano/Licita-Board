-- Fase 09 · bloco 9.3/10.4 (spec 09 §6): modo sessão. A pessoa registra os marcos da sessão; o sistema avisa na hora quem decide o recurso.
-- O sistema NÃO acessa o portal, não lê lance nem chat e não manifesta nada (regra 17). ⚖️ "imediato" segue não validado pelo jurídico.

-- migrate:up
create table priv.sessao_marcos (
  id                uuid primary key default core.uuid_v7(),
  empresa_id        uuid not null references core.empresas (id) on delete cascade,
  acompanhamento_id uuid not null,
  participacao_id   uuid,
  marco             text not null check (marco in ('sessao_aberta', 'lances_encerrados', 'arrematante_definido', 'habilitacao_em_julgamento',
                                                   'prazo_intencao_aberto', 'intencao_manifestada', 'intencao_dispensada', 'sessao_suspensa', 'sessao_encerrada')),
  ocorrido_em       timestamptz not null default now(),
  duracao_min       int check (duracao_min between 1 and 1440),
  prazo_fim         timestamptz,  -- ocorrido_em + duracao_min, gravado uma vez: painel, agenda e alerta leem o mesmo número
  classificacao     int check (classificacao between 1 and 999),
  arrematante_cnpj  text check (arrematante_cnpj ~ '^[0-9A-Z]{14}$'),
  arrematante_nome  text check (char_length(arrematante_nome) <= 200),
  observacao        text check (char_length(observacao) <= 500),
  substitui_id      uuid unique,  -- correção: o marco anterior continua no histórico
  prazo_id          uuid,         -- qual prazo de intenção a decisão (manifestada ou dispensada) encerra
  registrado_em     timestamptz not null default clock_timestamp(),  -- hora do primeiro registro: a correção herda a do marco original
  created_at        timestamptz not null default clock_timestamp(),  -- não now(): quem esperou a trava registrou depois de quem a tinha
  updated_at        timestamptz not null default now(),
  created_by        uuid default core.usuario_atual(),
  deleted_at        timestamptz,
  unique (id, empresa_id),
  foreign key (acompanhamento_id, empresa_id) references priv.acompanhamentos (id, empresa_id) on delete cascade,
  foreign key (participacao_id, empresa_id) references priv.participacoes (id, empresa_id) on delete cascade,
  foreign key (substitui_id, empresa_id) references priv.sessao_marcos (id, empresa_id) on delete cascade,
  foreign key (prazo_id, empresa_id) references priv.sessao_marcos (id, empresa_id) on delete cascade,
  check (prazo_id is null or marco in ('intencao_manifestada', 'intencao_dispensada')),
  check ((duracao_min is null) = (prazo_fim is null)),
  check (duracao_min is null or marco = 'prazo_intencao_aberto'),
  check (num_nonnulls(classificacao, arrematante_cnpj, arrematante_nome) = 0 or marco = 'arrematante_definido')
);
create index sessao_marcos_acomp_idx on priv.sessao_marcos (acompanhamento_id, ocorrido_em desc);
create index sessao_marcos_empresa_idx on priv.sessao_marcos (empresa_id);
create index sessao_marcos_prazo_idx on priv.sessao_marcos (prazo_id) where prazo_id is not null;
alter table priv.sessao_marcos enable row level security;
create policy sessao_marcos_select on priv.sessao_marcos for select to vv_api using (deleted_at is null and core.has_permission(empresa_id, 'agenda', 'visualizar'));
grant select on priv.sessao_marcos to vv_api, vv_worker;  -- escrita só pelas funções abaixo
grant select (id, empresa_id, participacao_id, resultado_final, classificacao, registrado_por, gatilho_recursal) on priv.resultados_item to vv_worker;
create trigger sessao_marcos_updated_at before update on priv.sessao_marcos for each row execute function core.set_updated_at();
create trigger sessao_marcos_audit after insert or update on priv.sessao_marcos for each row execute function audit.registrar('empresa_id', 'observacao,arrematante_nome');
alter table priv.sessao_marcos enable always trigger sessao_marcos_audit;

-- lembrete de abertura: o worker consulta a cada minuto
create index acompanhamentos_abertura_idx on priv.acompanhamentos (data_abertura) where deleted_at is null;

-- um alerta por marco, por (resultado, sessão) e por data de abertura
alter table priv.agenda_alertas drop constraint agenda_alertas_marco_check;
alter table priv.agenda_alertas add constraint agenda_alertas_marco_check
  check (marco in ('D-5', 'D-3', 'D-1', 'D0', 'escalonado', 'perdido') or marco ~ '^(sessao|abertura):[0-9a-f:-]{1,80}$');

-- O marco que abriu a sessão em andamento (nulo = não há): aberta, sem encerramento posterior e com algum marco nas últimas 12 h.
-- Roda com o acesso de quem chama (RLS na API; as funções abaixo já conferiram a permissão).
create function priv.sessao_atual(p_empresa uuid, p_acomp uuid)
returns uuid
language sql
stable
set search_path = ''
as $$
  with v as (
    select m.id, m.marco, m.ocorrido_em, m.created_at from priv.sessao_marcos m
     where m.acompanhamento_id = p_acomp and m.empresa_id = p_empresa and m.deleted_at is null
       and not exists (select 1 from priv.sessao_marcos s where s.substitui_id = m.id))
  select a.id from v a
   where a.marco = 'sessao_aberta' and (select max(ocorrido_em) from v) > now() - interval '12 hours'
     and not exists (select 1 from v e where e.marco = 'sessao_encerrada' and (e.ocorrido_em, e.created_at) >= (a.ocorrido_em, a.created_at))
   order by a.ocorrido_em desc, a.created_at desc limit 1
$$;

-- Prazos de intenção ainda sem decisão, do que termina antes para o que termina depois (até 24 h depois do fim). Concluir o evento pela agenda
-- decide tudo o que estava aberto até ali, a menos que a pessoa desfaça a conclusão em seguida.
create function priv.prazos_intencao(p_empresa uuid, p_acomp uuid)
returns table (id uuid, participacao_id uuid, ocorrido_em timestamptz, duracao_min int, fim timestamptz)
language sql
stable
set search_path = ''
as $$
  select m.id, m.participacao_id, m.ocorrido_em, m.duracao_min, m.prazo_fim from priv.sessao_marcos m
   where m.acompanhamento_id = p_acomp and m.empresa_id = p_empresa and m.deleted_at is null and m.marco = 'prazo_intencao_aberto'
     and coalesce(m.prazo_fim, m.ocorrido_em) > now() - interval '24 hours'
     and not exists (select 1 from priv.sessao_marcos s where s.substitui_id = m.id)
     and not exists (select 1 from priv.sessao_marcos d where d.prazo_id = m.id)
     and not exists (select 1 from priv.agenda_eventos ev join priv.agenda_evento_historico h on h.evento_id = ev.id
                      where ev.acompanhamento_id = p_acomp and ev.empresa_id = p_empresa and ev.tipo = 'intencao_recurso' and h.campo = 'status'
                        and h.depois in ('protocolado', 'respondido', 'dispensado') and h.em > m.registrado_em
                        and not exists (select 1 from (select h2.depois, h2.motivo from priv.agenda_evento_historico h2
                                                        where h2.evento_id = h.evento_id and h2.campo = 'status' and h2.em > h.em order by h2.em limit 1) seguinte
                                         where seguinte.depois not in ('protocolado', 'respondido', 'dispensado')
                                           and seguinte.motivo is distinct from 'fato novo registrado no modo sessão'))
   order by coalesce(m.prazo_fim, m.ocorrido_em), m.created_at
$$;

-- Interna (sem grant). Lança a intenção na agenda, que tem um evento só por licitação: a base nunca é anterior ao fim de um prazo sem decisão.
-- p_reabre: fato novo faz o que estava concluído voltar a pedir decisão. Limite antigo ou ajustado à mão sai junto, senão a rodada da agenda
-- marcaria "prazo perdido" com o prazo novo correndo.
create function priv.lancar_intencao(p_empresa uuid, p_acomp uuid, p_base timestamptz, p_prazo_mudou boolean, p_reabre boolean)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_base timestamptz;
  v_ev record;
  v_reabre boolean;
begin
  select greatest(p_base, max(coalesce(z.fim, z.ocorrido_em))) into v_base from priv.prazos_intencao(p_empresa, p_acomp) z;
  perform priv.registrar_fato(p_empresa, p_acomp, 'intencao_recurso', v_base);
  select id, status into v_ev from priv.agenda_eventos where acompanhamento_id = p_acomp and empresa_id = p_empresa and tipo = 'intencao_recurso' for update;
  v_reabre := (p_reabre and v_ev.status in ('protocolado', 'respondido', 'dispensado', 'prazo_perdido'))
           or (p_prazo_mudou and v_ev.status = 'prazo_perdido' and v_base > now());
  if v_reabre then
    insert into priv.agenda_evento_historico (empresa_id, evento_id, em, campo, antes, depois, motivo)
    values (p_empresa, v_ev.id, clock_timestamp(), 'status', v_ev.status, 'sugerido', 'fato novo registrado no modo sessão');
  end if;
  if v_reabre or p_prazo_mudou then
    update priv.agenda_eventos set status = case when v_reabre then 'sugerido' else status end, data_limite_legal = null, data_interna_recomendada = null, origem_prazo = 'regra'
     where id = v_ev.id;
  end if;
end;
$$;

-- Interna (sem grant). Depois de uma decisão: se resta outro prazo, o evento segue aberto; senão conclui (manifestada em algum prazo vence "não recorrer").
create function priv.fechar_intencao(p_empresa uuid, p_acomp uuid, p_motivo text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_resta timestamptz;
  v_ev record;
  v_novo text;
begin
  select max(coalesce(z.fim, z.ocorrido_em)) into v_resta from priv.prazos_intencao(p_empresa, p_acomp) z;
  if v_resta is not null then
    perform priv.lancar_intencao(p_empresa, p_acomp, v_resta, true, false);
    return;
  end if;
  v_novo := case when exists (select 1 from priv.sessao_marcos m where m.acompanhamento_id = p_acomp and m.empresa_id = p_empresa and m.marco = 'intencao_manifestada'
                                 and m.deleted_at is null and m.created_at > now() - interval '24 hours') then 'protocolado' else 'dispensado' end;
  select id, status into v_ev from priv.agenda_eventos where acompanhamento_id = p_acomp and empresa_id = p_empresa and tipo = 'intencao_recurso' for update;
  update priv.agenda_eventos set status = v_novo, justificativa = p_motivo where id = v_ev.id;
  insert into priv.agenda_evento_historico (empresa_id, evento_id, em, campo, antes, depois, motivo)
  values (p_empresa, v_ev.id, clock_timestamp(), 'status', v_ev.status, v_novo, p_motivo);
end;
$$;

-- Interna (sem grant). Havendo prazo sem decisão, quem decide diz qual: um prazo aberto enquanto a pessoa digitava não é encerrado sem ela ver.
create function priv.conferir_prazo_decidido(p_empresa uuid, p_acomp uuid, p_prazo uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_prazo is null and exists (select 1 from priv.prazos_intencao(p_empresa, p_acomp)) then
    raise exception 'há prazo de intenção sem decisão: atualize a tela e escolha qual' using errcode = 'invalid_parameter_value';
  end if;
  if p_prazo is not null and not exists (select 1 from priv.prazos_intencao(p_empresa, p_acomp) z where z.id = p_prazo) then
    raise exception 'este prazo já foi decidido ou corrigido: atualize a tela' using errcode = 'invalid_parameter_value';
  end if;
end;
$$;

-- Registra um marco ou corrige um anterior (p_substitui: o acompanhamento, o tipo e, se não informada, a hora vêm dele).
-- Sem permissão, alheio ou inexistente: P0002 (404).
create function priv.registrar_marco_sessao(
  p_empresa uuid, p_acomp uuid, p_marco text, p_ocorrido timestamptz, p_participacao uuid, p_duracao int, p_classificacao int,
  p_cnpj text, p_nome text, p_obs text, p_substitui uuid default null, p_prazo uuid default null
) returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_antes priv.sessao_marcos;
  v_acomp uuid := p_acomp;
  v_marco text := p_marco;
  v_quando timestamptz;
  v_fim timestamptz;
  v_cnpj text := nullif(upper(regexp_replace(coalesce(p_cnpj, ''), '[^0-9A-Za-z]', '', 'g')), '');
  v_sessao uuid;
  v_id uuid;
begin
  if not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if p_substitui is not null then
    select acompanhamento_id, marco into v_acomp, v_marco from priv.sessao_marcos where id = p_substitui and empresa_id = p_empresa and deleted_at is null;
  end if;
  -- a trava no acompanhamento põe em fila os registros de duas pessoas na mesma sessão
  perform 1 from priv.acompanhamentos where id = v_acomp and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if v_marco = 'intencao_dispensada' then
    raise exception '"não vamos recorrer" é decisão do jurídico, em ação própria' using errcode = 'invalid_parameter_value';
  end if;
  v_sessao := priv.sessao_atual(p_empresa, v_acomp);
  if p_substitui is not null then
    select * into v_antes from priv.sessao_marcos where id = p_substitui;
    if exists (select 1 from priv.sessao_marcos where substitui_id = p_substitui) then
      raise exception 'este marco já foi corrigido: corrija o mais recente' using errcode = 'invalid_parameter_value';
    end if;
  elsif v_marco = 'sessao_aberta' and v_sessao is not null then
    raise exception 'a sessão já está aberta' using errcode = 'invalid_parameter_value';
  elsif v_marco not in ('sessao_aberta', 'intencao_manifestada') and v_sessao is null then
    raise exception 'abra a sessão antes de registrar este marco' using errcode = 'invalid_parameter_value';
  end if;
  v_quando := coalesce(p_ocorrido, v_antes.ocorrido_em, now());
  if v_quando > now() or v_quando < now() - interval '24 hours' then
    raise exception 'o horário precisa estar nas últimas 24 horas, nunca no futuro' using errcode = 'invalid_parameter_value';
  end if;
  if v_marco = 'sessao_encerrada' and v_quando < (select ocorrido_em from priv.sessao_marcos where id = v_sessao) then
    raise exception 'o encerramento não pode ser antes da abertura' using errcode = 'invalid_parameter_value';
  end if;
  if v_cnpj is not null and not core.cnpj_valido(v_cnpj) then
    raise exception 'CNPJ da arrematante inválido' using errcode = 'invalid_parameter_value';
  end if;
  if p_participacao is not null and not exists (
    select 1 from priv.participacoes where id = p_participacao and acompanhamento_id = v_acomp and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if (select count(*) from priv.sessao_marcos where acompanhamento_id = v_acomp and created_at > now() - interval '24 hours') >= 200 then
    raise exception 'limite de 200 registros por dia nesta sessão' using errcode = 'program_limit_exceeded';
  end if;
  -- cada prazo avisa várias pessoas: sem este teto, correções em série encheriam a caixa e o push de todos
  if v_marco = 'prazo_intencao_aberto' and (select count(*) from priv.sessao_marcos where acompanhamento_id = v_acomp and marco = v_marco and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'limite de 20 registros de prazo por hora nesta sessão' using errcode = 'program_limit_exceeded';
  end if;
  if v_marco = 'intencao_manifestada' and p_substitui is null then
    perform priv.conferir_prazo_decidido(p_empresa, v_acomp, p_prazo);
  end if;
  v_fim := v_quando + make_interval(mins => p_duracao);
  insert into priv.sessao_marcos (empresa_id, acompanhamento_id, participacao_id, marco, ocorrido_em, duracao_min, prazo_fim, classificacao, arrematante_cnpj,
                                  arrematante_nome, observacao, substitui_id, prazo_id, registrado_em)
  values (p_empresa, v_acomp, p_participacao, v_marco, v_quando, p_duracao, v_fim, p_classificacao, v_cnpj, nullif(btrim(p_nome), ''), nullif(btrim(p_obs), ''), p_substitui,
          case when p_substitui is null then p_prazo else v_antes.prazo_id end, coalesce(v_antes.registrado_em, clock_timestamp()))
  returning id into v_id;

  if v_marco = 'prazo_intencao_aberto' then
    update priv.sessao_marcos set prazo_id = v_id where prazo_id = p_substitui;  -- prazo já decidido e depois corrigido continua decidido
    if exists (select 1 from priv.prazos_intencao(p_empresa, v_acomp) z where z.id = v_id) then
      perform priv.lancar_intencao(p_empresa, v_acomp, coalesce(v_fim, v_quando), true, p_substitui is null);
      if p_substitui is null or v_fim is distinct from v_antes.prazo_fim then  -- corrigido sem mudar o fim: o aviso do marco anterior segue valendo
        perform ops.enfileirar('alerta_sessao', p_empresa, jsonb_build_object('marco_id', v_id), 'alerta_sessao:' || v_id);
      end if;
    end if;
  elsif v_marco = 'intencao_manifestada' then
    if p_substitui is null then
      if not exists (select 1 from priv.agenda_eventos where acompanhamento_id = v_acomp and tipo = 'intencao_recurso') then
        perform priv.registrar_fato(p_empresa, v_acomp, 'intencao_recurso', v_quando);
      end if;
      perform priv.fechar_intencao(p_empresa, v_acomp, 'intenção manifestada no portal, registrada no modo sessão');
    end if;
    -- ⚖️ razões: a regra da agenda conta da data registrada. Um prazo de razões já lançado (por outra base) não é mexido.
    if not exists (select 1 from priv.agenda_eventos where acompanhamento_id = v_acomp and tipo = 'razoes_recurso' and base_data is distinct from v_antes.ocorrido_em) then
      perform priv.registrar_fato(p_empresa, v_acomp, 'razoes_recurso', v_quando);
    end if;
  end if;
  return v_id;
end;
$$;

-- "Não vamos recorrer": decisão do jurídico, com justificativa (no histórico do evento). Encerra um prazo; sem outro prazo aberto, conclui o evento.
create function priv.descartar_intencao(p_empresa uuid, p_acomp uuid, p_justificativa text, p_prazo uuid default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_just text := btrim(coalesce(p_justificativa, ''));
begin
  if not core.has_permission(p_empresa, 'juridico', 'elaborar_peca') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  perform 1 from priv.acompanhamentos where id = p_acomp and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if char_length(v_just) not between 10 and 1000 then
    raise exception 'informe a justificativa (10 a 1000 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_status from priv.agenda_eventos where acompanhamento_id = p_acomp and empresa_id = p_empresa and tipo = 'intencao_recurso' for update;
  if not found then
    raise exception 'ainda não há prazo de intenção de recurso registrado' using errcode = 'invalid_parameter_value';
  end if;
  if v_status in ('protocolado', 'respondido') then
    raise exception 'a intenção já foi manifestada' using errcode = 'invalid_parameter_value';
  end if;
  perform priv.conferir_prazo_decidido(p_empresa, p_acomp, p_prazo);
  insert into priv.sessao_marcos (empresa_id, acompanhamento_id, marco, prazo_id) values (p_empresa, p_acomp, 'intencao_dispensada', p_prazo);
  perform priv.fechar_intencao(p_empresa, p_acomp, v_just);
end;
$$;

-- Push (migration 20261212100000): igual, mas os avisos da sessão têm limite próprio (30 por hora, por empresa): os outros avisos não os calam.
create or replace function core.enfileirar_push_notificacao()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.tipo <> 'ato_pncp'
     and exists (select 1 from core.dispositivos_push d where d.usuario_id = new.usuario_id and d.revogado_em is null)
     and (case when new.tipo in ('sessao_intencao', 'sessao_abertura')
              then (select count(*) from core.notificacoes n where n.usuario_id = new.usuario_id and n.empresa_id = new.empresa_id and n.tipo = new.tipo
                       and n.created_at > now() - interval '1 hour') <= 30
              else (select count(*) from ops.jobs j where j.tipo = 'push_notificacao' and j.payload ->> 'usuario_id' = new.usuario_id::text
                       and j.created_at > now() - interval '1 hour') < 5 end) then
    perform ops.enfileirar('push_notificacao', null,
                           jsonb_build_object('notificacao_id', new.id, 'usuario_id', new.usuario_id), 'push:' || new.id);
  end if;
  return new;
end;
$$;

-- registrar_resultado (migration 20261113100000): igual, mais o aviso imediato quando há sessão aberta.
create or replace function priv.registrar_resultado(
  p_empresa uuid, p_participacao uuid, p_resultado text, p_valor_inicial numeric, p_valor_final numeric, p_classificacao int, p_melhor_lance numeric,
  p_vencedora_cnpj text, p_vencedora_nome text, p_vencedora_marca_modelo text, p_motivo text, p_habilitacao text, p_quando timestamptz
) returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_acomp uuid;
  v_cnpj text := nullif(upper(regexp_replace(coalesce(p_vencedora_cnpj, ''), '[^0-9A-Za-z]', '', 'g')), '');
  v_gatilho boolean;
  v_sessao uuid;
  v_novo boolean;
begin
  if not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select acompanhamento_id into v_acomp from priv.participacoes where id = p_participacao and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'participação não encontrada' using errcode = 'no_data_found';
  end if;
  perform 1 from priv.acompanhamentos where id = v_acomp and empresa_id = p_empresa for update;  -- a mesma trava do modo sessão: não grava por cima de um prazo que não viu
  if v_cnpj is not null and not core.cnpj_valido(v_cnpj) then
    raise exception 'CNPJ da vencedora inválido' using errcode = 'invalid_parameter_value';
  end if;
  if p_resultado in ('perdida', 'inabilitada', 'desclassificada') and char_length(btrim(coalesce(p_motivo, ''))) < 5 then
    raise exception 'informe o motivo (perda, inabilitação ou desclassificação)' using errcode = 'invalid_parameter_value';
  end if;
  v_gatilho := p_resultado in ('perdida', 'inabilitada', 'desclassificada') or coalesce(p_classificacao, 1) > 1;
  v_novo := not exists (select 1 from priv.resultados_item where participacao_id = p_participacao and gatilho_recursal);
  insert into priv.resultados_item (empresa_id, participacao_id, resultado_final, valor_inicial, valor_final, classificacao, melhor_lance, vencedora_cnpj, vencedora_nome,
                                    vencedora_marca_modelo, motivo_perda, situacao_habilitacao, ocorrido_em, gatilho_recursal)
  values (p_empresa, p_participacao, p_resultado, p_valor_inicial, p_valor_final, p_classificacao, p_melhor_lance, v_cnpj, nullif(btrim(p_vencedora_nome), ''),
          nullif(btrim(p_vencedora_marca_modelo), ''), nullif(btrim(p_motivo), ''), coalesce(p_habilitacao, 'a_confirmar'), coalesce(p_quando, now()), v_gatilho)
  on conflict (participacao_id) do update set resultado_final = excluded.resultado_final, valor_inicial = excluded.valor_inicial, valor_final = excluded.valor_final,
    classificacao = excluded.classificacao, melhor_lance = excluded.melhor_lance, vencedora_cnpj = excluded.vencedora_cnpj, vencedora_nome = excluded.vencedora_nome,
    vencedora_marca_modelo = excluded.vencedora_marca_modelo, motivo_perda = excluded.motivo_perda, situacao_habilitacao = excluded.situacao_habilitacao,
    ocorrido_em = excluded.ocorrido_em, gatilho_recursal = excluded.gatilho_recursal
  returning id into v_id;
  update priv.participacoes set status = p_resultado where id = p_participacao;
  if v_gatilho then
    v_sessao := priv.sessao_atual(p_empresa, v_acomp);
    -- desfavorável novo com a sessão aberta: outro item pode ter sido decidido antes, este ainda não foi
    perform priv.lancar_intencao(p_empresa, v_acomp, coalesce(p_quando, now()), false, v_novo and v_sessao is not null);
    if v_sessao is not null then  -- com a sessão aberta, avisa na hora (um aviso por item e sessão)
      perform ops.enfileirar('alerta_sessao', p_empresa, jsonb_build_object('resultado_id', v_id, 'sessao_id', v_sessao), 'alerta_sessao:' || v_id || ':' || v_sessao);
    end if;
  end if;
  return v_id;
end;
$$;

revoke all on function priv.sessao_atual(uuid, uuid), priv.prazos_intencao(uuid, uuid), priv.lancar_intencao(uuid, uuid, timestamptz, boolean, boolean),
  priv.fechar_intencao(uuid, uuid, text), priv.conferir_prazo_decidido(uuid, uuid, uuid),
  priv.registrar_marco_sessao(uuid, uuid, text, timestamptz, uuid, int, int, text, text, text, uuid, uuid), priv.descartar_intencao(uuid, uuid, text, uuid) from public;
grant execute on function priv.sessao_atual(uuid, uuid), priv.prazos_intencao(uuid, uuid),
  priv.registrar_marco_sessao(uuid, uuid, text, timestamptz, uuid, int, int, text, text, text, uuid, uuid), priv.descartar_intencao(uuid, uuid, text, uuid) to vv_api;

-- migrate:down
create or replace function priv.registrar_resultado(
  p_empresa uuid, p_participacao uuid, p_resultado text, p_valor_inicial numeric, p_valor_final numeric, p_classificacao int, p_melhor_lance numeric,
  p_vencedora_cnpj text, p_vencedora_nome text, p_vencedora_marca_modelo text, p_motivo text, p_habilitacao text, p_quando timestamptz
) returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_acomp uuid;
  v_cnpj text := nullif(upper(regexp_replace(coalesce(p_vencedora_cnpj, ''), '[^0-9A-Za-z]', '', 'g')), '');
  v_gatilho boolean;
begin
  if not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select acompanhamento_id into v_acomp from priv.participacoes where id = p_participacao and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'participação não encontrada' using errcode = 'no_data_found';
  end if;
  if v_cnpj is not null and not core.cnpj_valido(v_cnpj) then
    raise exception 'CNPJ da vencedora inválido' using errcode = 'invalid_parameter_value';
  end if;
  if p_resultado in ('perdida', 'inabilitada', 'desclassificada') and char_length(btrim(coalesce(p_motivo, ''))) < 5 then
    raise exception 'informe o motivo (perda, inabilitação ou desclassificação)' using errcode = 'invalid_parameter_value';
  end if;
  v_gatilho := p_resultado in ('perdida', 'inabilitada', 'desclassificada') or coalesce(p_classificacao, 1) > 1;
  insert into priv.resultados_item (empresa_id, participacao_id, resultado_final, valor_inicial, valor_final, classificacao, melhor_lance, vencedora_cnpj, vencedora_nome,
                                    vencedora_marca_modelo, motivo_perda, situacao_habilitacao, ocorrido_em, gatilho_recursal)
  values (p_empresa, p_participacao, p_resultado, p_valor_inicial, p_valor_final, p_classificacao, p_melhor_lance, v_cnpj, nullif(btrim(p_vencedora_nome), ''),
          nullif(btrim(p_vencedora_marca_modelo), ''), nullif(btrim(p_motivo), ''), coalesce(p_habilitacao, 'a_confirmar'), coalesce(p_quando, now()), v_gatilho)
  on conflict (participacao_id) do update set resultado_final = excluded.resultado_final, valor_inicial = excluded.valor_inicial, valor_final = excluded.valor_final,
    classificacao = excluded.classificacao, melhor_lance = excluded.melhor_lance, vencedora_cnpj = excluded.vencedora_cnpj, vencedora_nome = excluded.vencedora_nome,
    vencedora_marca_modelo = excluded.vencedora_marca_modelo, motivo_perda = excluded.motivo_perda, situacao_habilitacao = excluded.situacao_habilitacao,
    ocorrido_em = excluded.ocorrido_em, gatilho_recursal = excluded.gatilho_recursal
  returning id into v_id;
  update priv.participacoes set status = p_resultado where id = p_participacao;
  if v_gatilho then
    perform priv.registrar_fato(p_empresa, v_acomp, 'intencao_recurso', coalesce(p_quando, now()));
  end if;
  return v_id;
end;
$$;
create or replace function core.enfileirar_push_notificacao()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.tipo <> 'ato_pncp'
     and exists (select 1 from core.dispositivos_push d where d.usuario_id = new.usuario_id and d.revogado_em is null)
     and (select count(*) from ops.jobs j
           where j.tipo = 'push_notificacao' and j.payload ->> 'usuario_id' = new.usuario_id::text
             and j.created_at > now() - interval '1 hour') < 5 then
    perform ops.enfileirar('push_notificacao', null,
                           jsonb_build_object('notificacao_id', new.id, 'usuario_id', new.usuario_id), 'push:' || new.id);
  end if;
  return new;
end;
$$;
drop function priv.descartar_intencao(uuid, uuid, text, uuid), priv.registrar_marco_sessao(uuid, uuid, text, timestamptz, uuid, int, int, text, text, text, uuid, uuid),
  priv.conferir_prazo_decidido(uuid, uuid, uuid), priv.fechar_intencao(uuid, uuid, text), priv.lancar_intencao(uuid, uuid, timestamptz, boolean, boolean),
  priv.prazos_intencao(uuid, uuid), priv.sessao_atual(uuid, uuid);
delete from ops.jobs where tipo = 'alerta_sessao';
delete from priv.agenda_alertas where marco ~ '^(sessao|abertura):';
alter table priv.agenda_alertas drop constraint agenda_alertas_marco_check;
alter table priv.agenda_alertas add constraint agenda_alertas_marco_check check (marco in ('D-5', 'D-3', 'D-1', 'D0', 'escalonado', 'perdido'));
drop index priv.acompanhamentos_abertura_idx;
revoke select (id, empresa_id, participacao_id, resultado_final, classificacao, registrado_por, gatilho_recursal) on priv.resultados_item from vv_worker;
drop table priv.sessao_marcos;
