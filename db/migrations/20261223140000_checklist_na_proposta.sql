-- Fase 08 (8.5 e 8.6): a validação da proposta usa o checklist documental do edital (serviço único da Fase 03) e cita a exigência pelo nome.

-- migrate:up
grant select (nome) on pub.tipos_documento to vv_worker;

-- Tirar uma exigência também refaz o checklist: a proposta pode estar bloqueada só por ela.
create or replace function priv.remover_exigencia_checklist(p_empresa uuid, p_exigencia uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_acomp uuid;
begin
  if not core.has_permission(p_empresa, 'documentos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  update priv.checklist_exigencias set deleted_at = now() where id = p_exigencia and empresa_id = p_empresa and deleted_at is null
  returning acompanhamento_id into v_acomp;
  if not found then
    raise exception 'exigência não encontrada' using errcode = 'no_data_found';
  end if;
  perform priv.enfileirar_checklist(p_empresa, v_acomp);
end;
$$;

-- migrate:down
create or replace function priv.remover_exigencia_checklist(p_empresa uuid, p_exigencia uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not core.has_permission(p_empresa, 'documentos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  update priv.checklist_exigencias set deleted_at = now() where id = p_exigencia and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'exigência não encontrada' using errcode = 'no_data_found';
  end if;
end;
$$;
revoke select (nome) on pub.tipos_documento from vv_worker;
