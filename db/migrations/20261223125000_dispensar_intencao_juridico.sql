-- Fase 09 §6: dispensar a intenção de recurso é decisão do jurídico também pela tela da agenda, não só pelo modo sessão.

-- migrate:up
-- mudar_status_evento (migration 20261108100000): igual, e pede juridico/elaborar_peca para dispensar a intenção de recurso.
create or replace function priv.mudar_status_evento(p_empresa uuid, p_evento uuid, p_status text, p_justificativa text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ev record;
  v_just text := nullif(btrim(p_justificativa), '');
begin
  if not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if p_status not in ('sugerido', 'em_elaboracao', 'em_revisao', 'aprovado', 'protocolado', 'respondido', 'dispensado') then
    raise exception 'status inválido (Prazo perdido é marcado pelo sistema)' using errcode = 'invalid_parameter_value';
  end if;
  select id, status, tipo into v_ev from priv.agenda_eventos where id = p_evento and empresa_id = p_empresa for update;
  if not found then
    raise exception 'evento não encontrado' using errcode = 'no_data_found';
  end if;
  if v_ev.tipo = 'intencao_recurso' and p_status = 'dispensado' and not core.has_permission(p_empresa, 'juridico', 'elaborar_peca') then
    raise exception 'só quem elabora peças jurídicas dispensa a intenção de recurso' using errcode = 'insufficient_privilege';
  end if;
  if (p_status = 'dispensado' or v_ev.status = 'prazo_perdido') and (v_just is null or char_length(v_just) < 10) then
    raise exception 'informe a justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  update priv.agenda_eventos set status = p_status, justificativa = coalesce(v_just, justificativa) where id = p_evento;
  insert into priv.agenda_evento_historico (empresa_id, evento_id, campo, antes, depois, motivo)
  values (p_empresa, p_evento, 'status', v_ev.status, p_status, v_just);
end;
$$;

-- migrate:down
create or replace function priv.mudar_status_evento(p_empresa uuid, p_evento uuid, p_status text, p_justificativa text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ev record;
  v_just text := nullif(btrim(p_justificativa), '');
begin
  if not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if p_status not in ('sugerido', 'em_elaboracao', 'em_revisao', 'aprovado', 'protocolado', 'respondido', 'dispensado') then
    raise exception 'status inválido (Prazo perdido é marcado pelo sistema)' using errcode = 'invalid_parameter_value';
  end if;
  select id, status into v_ev from priv.agenda_eventos where id = p_evento and empresa_id = p_empresa for update;
  if not found then
    raise exception 'evento não encontrado' using errcode = 'no_data_found';
  end if;
  if (p_status = 'dispensado' or v_ev.status = 'prazo_perdido') and (v_just is null or char_length(v_just) < 10) then
    raise exception 'informe a justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  update priv.agenda_eventos set status = p_status, justificativa = coalesce(v_just, justificativa) where id = p_evento;
  insert into priv.agenda_evento_historico (empresa_id, evento_id, campo, antes, depois, motivo)
  values (p_empresa, p_evento, 'status', v_ev.status, p_status, v_just);
end;
$$;
