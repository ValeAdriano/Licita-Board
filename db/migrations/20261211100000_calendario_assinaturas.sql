-- Fase 13 · 13.3-a (Q-52): assinatura de calendário (.ics) por pessoa e por empresa. O token (32 bytes) é gerado na API e mostrado uma vez; o banco guarda só
-- core.hash_token. A leitura pública do feed passa por priv.feed_calendario (sem sessão), que confere assinatura ativa, usuário, vínculo, empresa e
-- agenda/visualizar numa só consulta e devolve só campos não sensíveis. Falha = null (a API responde 404 idêntico). Perdeu vínculo ou usuário
-- desativado: trigger revoga e reativar não ressuscita. 90 dias sem uso = revogada (conferido no feed).
-- Decisão: perder agenda/visualizar ou desativar a EMPRESA não revoga a linha; o feed recusa enquanto isso (e volta a servir se a permissão voltar).
-- priv.validar_assinatura_calendario é a conferência leve que a API faz a cada pedido, mesmo com o .ics em cache. Spec: docs/specs/fase-13.md §5.1.

-- migrate:up
alter table core.step_up_tokens drop constraint step_up_tokens_escopo_check;
alter table core.step_up_tokens add constraint step_up_tokens_escopo_check check (escopo in (
  'alterar_permissoes', 'exclusao_definitiva', 'preco_abaixo_minimo', 'proposta_final', 'aprovar_peca',
  'dados_bancarios', 'dados_pessoais', 'calendario_assinatura'
));

create table priv.calendario_assinaturas (
  id            uuid primary key default core.uuid_v7(),
  empresa_id    uuid not null references core.empresas (id) on delete cascade,
  usuario_id    uuid not null references core.usuarios (id),
  token_hash    bytea not null unique check (octet_length(token_hash) = 32),
  ultimo_uso_em timestamptz,  -- gravado no máximo 1x/hora pelo feed
  revogado_em   timestamptz,
  revogado_por  uuid references core.usuarios (id),  -- nulo = o sistema (trigger, expiração)
  created_at    timestamptz not null default now(),  -- = "criado_em" da spec
  updated_at    timestamptz not null default now(),
  created_by    uuid default core.usuario_atual(),
  deleted_at    timestamptz
);
create unique index calendario_assinaturas_ativa_uk on priv.calendario_assinaturas (empresa_id, usuario_id) where revogado_em is null;
create index calendario_assinaturas_empresa_idx on priv.calendario_assinaturas (empresa_id);
create index calendario_assinaturas_usuario_idx on priv.calendario_assinaturas (usuario_id) where revogado_em is null;

alter table priv.calendario_assinaturas enable row level security;
create policy calendario_assinaturas_select on priv.calendario_assinaturas for select to vv_api
  using (deleted_at is null and usuario_id = (select core.usuario_atual()) and core.has_permission(empresa_id, 'agenda', 'visualizar'));
-- Só leitura, por coluna (o hash nunca sai); escrita só pelas funções abaixo.
grant select (id, empresa_id, usuario_id, ultimo_uso_em, revogado_em, created_at) on priv.calendario_assinaturas to vv_api;

create trigger calendario_assinaturas_updated_at before update on priv.calendario_assinaturas for each row execute function core.set_updated_at();
-- O ultimo_uso_em do feed (1x/hora) não vai para a trilha: só insert, delete e as demais mudanças.
create trigger calendario_assinaturas_audit_ins after insert or delete on priv.calendario_assinaturas
  for each row execute function audit.registrar('empresa_id', 'token_hash');
create trigger calendario_assinaturas_audit_upd after update on priv.calendario_assinaturas
  for each row when (old.ultimo_uso_em is not distinct from new.ultimo_uso_em) execute function audit.registrar('empresa_id', 'token_hash');
alter table priv.calendario_assinaturas enable always trigger calendario_assinaturas_audit_ins;
alter table priv.calendario_assinaturas enable always trigger calendario_assinaturas_audit_upd;

-- Criar = rotacionar (revoga a ativa e cria outra). Exige vínculo real com agenda/visualizar (superadmin sem vínculo não assina) e step-up.
create function priv.criar_assinatura_calendario(p_empresa uuid, p_token_hash bytea, p_step_up uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_usuario uuid := core.usuario_atual();
  v_id uuid;
begin
  if v_usuario is null or not core.has_permission(p_empresa, 'agenda', 'visualizar') or not exists (
    select 1 from core.vinculos v join core.usuarios u on u.id = v.usuario_id join core.empresas e on e.id = v.empresa_id
      join core.permissoes p on p.vinculo_id = v.id
     where v.usuario_id = v_usuario and v.empresa_id = p_empresa and v.ativo and v.deleted_at is null
       and u.ativo and u.deleted_at is null and e.ativo and e.deleted_at is null
       and p.modulo = 'agenda' and p.acao = 'visualizar') then
    raise exception 'empresa não encontrada' using errcode = 'no_data_found';
  end if;
  if p_token_hash is null or octet_length(p_token_hash) <> 32 then
    raise exception 'token inválido' using errcode = 'invalid_parameter_value';
  end if;
  perform core.exigir_step_up(p_step_up, 'calendario_assinatura', p_empresa, 'calendario:' || p_empresa);
  update priv.calendario_assinaturas set revogado_em = now(), revogado_por = v_usuario
   where empresa_id = p_empresa and usuario_id = v_usuario and revogado_em is null;
  insert into priv.calendario_assinaturas (empresa_id, usuario_id, token_hash) values (p_empresa, v_usuario, p_token_hash) returning id into v_id;
  return v_id;
end;
$$;
grant execute on function priv.criar_assinatura_calendario(uuid, bytea, uuid) to vv_api;

-- Revogar a própria assinatura da empresa: sem atrito, idempotente (devolve se havia uma ativa).
create function priv.revogar_assinatura_calendario(p_empresa uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  update priv.calendario_assinaturas set revogado_em = now(), revogado_por = core.usuario_atual()
   where empresa_id = p_empresa and usuario_id = core.usuario_atual() and revogado_em is null;
  get diagnostics v_n = row_count;
  return v_n > 0;
end;
$$;
grant execute on function priv.revogar_assinatura_calendario(uuid) to vv_api;

-- Conferência leve do token (sem sessão): devolve a empresa se a assinatura vale agora, senão null. Revoga a de 90 dias sem uso e grava ultimo_uso_em (1x/hora).
create function priv.validar_assinatura_calendario(p_token_hash bytea)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_a record;
begin
  select a.id, a.empresa_id, a.usuario_id, a.ultimo_uso_em, a.created_at into v_a
    from priv.calendario_assinaturas a where a.token_hash = p_token_hash and a.revogado_em is null and a.deleted_at is null;
  if not found then
    return null;
  end if;
  if coalesce(v_a.ultimo_uso_em, v_a.created_at) < now() - interval '90 days' then
    update priv.calendario_assinaturas set revogado_em = now() where id = v_a.id;
    return null;
  end if;
  -- Vínculo real (sem atalho de superadmin) e permissão agenda/visualizar; o MFA da sessão não se aplica ao token (só lê).
  if not exists (
    select 1
      from core.vinculos v
      join core.usuarios u on u.id = v.usuario_id
      join core.empresas e on e.id = v.empresa_id
      join core.permissoes p on p.vinculo_id = v.id
     where v.usuario_id = v_a.usuario_id and v.empresa_id = v_a.empresa_id
       and v.ativo and v.deleted_at is null and u.ativo and u.deleted_at is null and e.ativo and e.deleted_at is null
       and p.modulo = 'agenda' and p.acao = 'visualizar') then
    return null;
  end if;
  if v_a.ultimo_uso_em is null or v_a.ultimo_uso_em < now() - interval '1 hour' then
    update priv.calendario_assinaturas set ultimo_uso_em = now() where id = v_a.id;
  end if;
  return v_a.empresa_id;
end;
$$;
grant execute on function priv.validar_assinatura_calendario(bytea) to vv_api;

-- Feed público (sem sessão). null = qualquer falha (indistinguível); '[]' = assinatura válida sem eventos na janela (hoje -30 a +180 dias, até 500).
-- Só devolve evento_id, tipo, status, data_limite_legal, provisorio, acompanhamento_id, updated_at: nada de órgão, objeto, edital, valor ou responsável.
create function priv.feed_calendario(p_token_hash bytea)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid := priv.validar_assinatura_calendario(p_token_hash);
begin
  if v_empresa is null then
    return null;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('evento_id', x.id, 'tipo', x.tipo, 'status', x.status, 'data_limite_legal', x.data_limite_legal,
                                        'provisorio', x.provisorio, 'acompanhamento_id', x.acompanhamento_id, 'updated_at', x.updated_at)
                     order by x.data_limite_legal, x.id)
      from (select ev.id, ev.tipo, ev.status, ev.data_limite_legal, ev.provisorio, ev.acompanhamento_id, ev.updated_at
              from priv.agenda_eventos ev
              join priv.acompanhamentos ac on ac.id = ev.acompanhamento_id and ac.deleted_at is null
             where ev.empresa_id = v_empresa and ev.status <> 'dispensado'
               and ev.data_limite_legal between now() - interval '30 days' and now() + interval '180 days'
             order by ev.data_limite_legal, ev.id limit 500) x
  ), '[]'::jsonb);
end;
$$;
grant execute on function priv.feed_calendario(bytea) to vv_api;

-- Perda de acesso revoga na hora; reativar não ressuscita (a assinatura revogada nunca volta a valer).
create function priv.revogar_assinaturas_vinculo() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update priv.calendario_assinaturas set revogado_em = now(), revogado_por = core.usuario_atual()
   where usuario_id = new.usuario_id and empresa_id = new.empresa_id and revogado_em is null;
  return new;
end;
$$;
create trigger vinculos_revogar_calendario after update of ativo, deleted_at on core.vinculos
  for each row when (not new.ativo or new.deleted_at is not null) execute function priv.revogar_assinaturas_vinculo();

create function priv.revogar_assinaturas_usuario() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update priv.calendario_assinaturas set revogado_em = now(), revogado_por = core.usuario_atual()
   where usuario_id = new.id and revogado_em is null;
  return new;
end;
$$;
create trigger usuarios_revogar_calendario after update of ativo, deleted_at on core.usuarios
  for each row when (not new.ativo or new.deleted_at is not null) execute function priv.revogar_assinaturas_usuario();

-- migrate:down
drop trigger vinculos_revogar_calendario on core.vinculos;
drop trigger usuarios_revogar_calendario on core.usuarios;
drop table priv.calendario_assinaturas;
drop function priv.revogar_assinaturas_vinculo(), priv.revogar_assinaturas_usuario(),
  priv.feed_calendario(bytea), priv.validar_assinatura_calendario(bytea), priv.revogar_assinatura_calendario(uuid), priv.criar_assinatura_calendario(uuid, bytea, uuid);
delete from core.step_up_tokens where escopo = 'calendario_assinatura';
alter table core.step_up_tokens drop constraint step_up_tokens_escopo_check;
alter table core.step_up_tokens add constraint step_up_tokens_escopo_check check (escopo in (
  'alterar_permissoes', 'exclusao_definitiva', 'preco_abaixo_minimo', 'proposta_final', 'aprovar_peca',
  'dados_bancarios', 'dados_pessoais'
));
