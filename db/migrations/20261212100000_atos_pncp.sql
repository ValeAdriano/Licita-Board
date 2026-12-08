-- Fase 13 · 13.5-b2 (Q-54): monitoramento de atos pós-disputa do PNCP. Colunas novas em priv.documentos_posteriores (origem, id_externo, hash, confiança),
-- propostas de evento na agenda (priv.agenda_propostas: nunca nasce evento sem confirmação de quem tem agenda/editar), função do worker que grava o ato
-- (idempotente por id_externo + hash; casa com o registro manual; removido pela pessoa não volta) e estado de checagem por compra.
-- ⚖️ Sem mapa ato → evento validado pelo jurídico: a proposta não leva data calculada; a pessoa informa tipo e data ao confirmar (origem_prazo manual,
-- provisório). Notificação só com texto genérico + link (sem órgão, objeto ou valor). Spec: docs/specs/fase-13.md §4.1.

-- migrate:up
alter table priv.documentos_posteriores
  add column origem text not null default 'manual' check (origem in ('manual', 'pncp')),
  add column id_externo text check (id_externo is null or char_length(id_externo) between 3 and 200),
  add column hash_conteudo text check (hash_conteudo is null or char_length(hash_conteudo) = 64),
  add column confianca text check (confianca in ('certa', 'provavel')),
  add constraint documentos_posteriores_pncp_chk check (origem = 'manual' or (id_externo is not null and hash_conteudo is not null and confianca is not null));
-- Inclui os removidos (deleted_at não entra no índice): documento que a pessoa removeu não volta.
create unique index documentos_posteriores_externo_uk on priv.documentos_posteriores (acompanhamento_id, origem, id_externo);
-- O worker lê só o que precisa para casar com o registro manual e conferir o estado.
grant select (id, empresa_id, acompanhamento_id, origem, tipo, subtipo, numero, data_ato, id_externo, deleted_at) on priv.documentos_posteriores to vv_worker;

create table priv.agenda_propostas (
  id                    uuid primary key default core.uuid_v7(),
  empresa_id            uuid not null references core.empresas (id) on delete cascade,
  acompanhamento_id     uuid not null,
  documento_posterior_id uuid not null,
  tipo_evento           text check (tipo_evento in ('resposta_administracao', 'intencao_recurso', 'razoes_recurso', 'contrarrazoes', 'regularizacao_fiscal_me_epp')),  -- nulo até o jurídico mapear (⚖️)
  data_base             date not null,  -- data do ato publicado
  status                text not null default 'pendente' check (status in ('pendente', 'confirmada', 'descartada')),
  decidido_por          uuid references core.usuarios (id),
  decidido_em           timestamptz,
  agenda_evento_id      uuid,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  created_by            uuid default core.usuario_atual(),
  deleted_at            timestamptz,
  foreign key (acompanhamento_id, empresa_id) references priv.acompanhamentos (id, empresa_id) on delete cascade,
  foreign key (documento_posterior_id, empresa_id) references priv.documentos_posteriores (id, empresa_id) on delete cascade,
  foreign key (agenda_evento_id, empresa_id) references priv.agenda_eventos (id, empresa_id),
  unique (documento_posterior_id),
  unique (id, empresa_id),
  check ((status = 'pendente' and decidido_por is null and decidido_em is null and agenda_evento_id is null)
      or (status = 'confirmada' and decidido_por is not null and decidido_em is not null and agenda_evento_id is not null)
      or (status = 'descartada' and decidido_por is not null and decidido_em is not null and agenda_evento_id is null))
);
create index agenda_propostas_acomp_idx on priv.agenda_propostas (acompanhamento_id) where deleted_at is null;
create index agenda_propostas_empresa_idx on priv.agenda_propostas (empresa_id);
create index agenda_propostas_evento_idx on priv.agenda_propostas (agenda_evento_id) where agenda_evento_id is not null;

alter table priv.agenda_propostas enable row level security;
create policy agenda_propostas_select on priv.agenda_propostas for select to vv_api
  using (deleted_at is null and core.has_permission(empresa_id, 'agenda', 'visualizar')
    -- documento removido ou acompanhamento removido: a proposta some junto
    and exists (select 1 from priv.documentos_posteriores d where d.id = documento_posterior_id and d.empresa_id = agenda_propostas.empresa_id and d.deleted_at is null)
    and exists (select 1 from priv.acompanhamentos a where a.id = acompanhamento_id and a.empresa_id = agenda_propostas.empresa_id and a.deleted_at is null));
grant select on priv.agenda_propostas to vv_api;  -- escrita só pelas funções abaixo
create trigger agenda_propostas_updated_at before update on priv.agenda_propostas for each row execute function core.set_updated_at();
create trigger agenda_propostas_audit after insert or update on priv.agenda_propostas for each row execute function audit.registrar();
alter table priv.agenda_propostas enable always trigger agenda_propostas_audit;

-- Estado de checagem por compra (dado público, uma linha por edital, não por empresa). Só SUPERADMIN lê (painel de saúde).
create table ops.atos_pncp_checagens (
  edital_id           uuid primary key references pub.editais (id) on delete cascade,
  ultimo_log_em       timestamptz,  -- maior logManutencaoDataInclusao do historico já visto (sem fuso na origem: o worker lê como UTC, só para comparar)
  checado_em          timestamptz,
  erro_tipo           text check (erro_tipo is null or char_length(erro_tipo) <= 100),  -- só o tipo da exceção
  falhas_consecutivas int not null default 0 check (falhas_consecutivas >= 0)
);
alter table ops.atos_pncp_checagens enable row level security;
create policy atos_pncp_checagens_select on ops.atos_pncp_checagens for select to vv_api using ((select core.is_superadmin()));
grant select on ops.atos_pncp_checagens to vv_api;
grant select, insert, update on ops.atos_pncp_checagens to vv_worker;

-- Um job por compra por dia (a mesma compra acompanhada por várias empresas é consultada uma vez).
create function ops.enfileirar_atos_pncp(p_edital uuid, p_hoje date)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform ops.enfileirar('monitorar_atos_pncp', null, jsonb_build_object('edital_id', p_edital), 'atos_pncp:' || p_edital || ':' || p_hoje);
end;
$$;
revoke all on function ops.enfileirar_atos_pncp(uuid, date) from public;
grant execute on function ops.enfileirar_atos_pncp(uuid, date) to vv_worker;

-- Grava um ato do PNCP para UM acompanhamento (a empresa vem do acompanhamento, nunca do chamador). Devolve 'novo', 'atualizado', 'casado' (registro
-- manual existente), 'igual', 'removido' (a pessoa removeu: não volta) ou 'ignorado' (contrato já cadastrado no módulo de contratos).
-- p_manual: id do registro manual que o worker casou (rules/atos_pncp.casa_manual); a função só confere que é um manual vivo, sem id_externo.
create function priv.gravar_ato_pncp(p_acomp uuid, p_ato jsonb, p_manual uuid default null)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_emp uuid;
  v_ex record;
  v_id uuid;
  v_tipo text := p_ato ->> 'tipo';
  v_ext text := p_ato ->> 'id_externo';
  v_hash text := p_ato ->> 'hash_conteudo';
  v_data date;
  v_link text := nullif(p_ato ->> 'link_publico', '');
  v_obs text := nullif(p_ato ->> 'observacao', '');
  v_num text := nullif(left(p_ato ->> 'numero', 80), '');
  v_sub text := nullif(p_ato ->> 'subtipo', '');
  v_conf text := p_ato ->> 'confianca';
begin
  select empresa_id into v_emp from priv.acompanhamentos where id = p_acomp and deleted_at is null;
  if not found then
    raise exception 'acompanhamento não encontrado' using errcode = 'no_data_found';
  end if;
  begin
    v_data := (p_ato ->> 'data_ato')::date;
  exception when others then
    raise exception 'data do ato inválida' using errcode = 'invalid_parameter_value';
  end;
  if v_ext is null or v_hash is null or v_data is null or coalesce(v_conf, '') not in ('certa', 'provavel') or v_tipo is null then
    raise exception 'ato incompleto' using errcode = 'invalid_parameter_value';
  end if;
  if v_tipo in ('contrato', 'ata_registro_precos', 'empenho')
     and exists (select 1 from priv.contratos where acompanhamento_id = p_acomp and empresa_id = v_emp and deleted_at is null) then
    return 'ignorado';
  end if;

  select id, origem, deleted_at, hash_conteudo into v_ex
    from priv.documentos_posteriores where acompanhamento_id = p_acomp and id_externo = v_ext for update;
  if found then
    if v_ex.deleted_at is not null then
      return 'removido';
    end if;
    if v_ex.hash_conteudo = v_hash then
      return 'igual';
    end if;
    if v_ex.origem = 'manual' then  -- campos digitados não são tocados; só guarda o novo hash
      update priv.documentos_posteriores set hash_conteudo = v_hash where id = v_ex.id;
    else  -- retificação: atualiza o ato, sem proposta nova
      update priv.documentos_posteriores
         set data_ato = v_data, numero = v_num, link_publico = coalesce(v_link, link_publico), observacao = v_obs, confianca = v_conf, hash_conteudo = v_hash
       where id = v_ex.id;
    end if;
    return 'atualizado';
  end if;

  if p_manual is not null then
    update priv.documentos_posteriores set id_externo = v_ext, hash_conteudo = v_hash
     where id = p_manual and acompanhamento_id = p_acomp and empresa_id = v_emp and origem = 'manual' and deleted_at is null and id_externo is null;
    if not found then
      raise exception 'registro manual inválido' using errcode = 'invalid_parameter_value';
    end if;
    return 'casado';
  end if;

  insert into priv.documentos_posteriores (empresa_id, acompanhamento_id, tipo, subtipo, data_ato, numero, link_publico, observacao, origem, id_externo, hash_conteudo, confianca)
  values (v_emp, p_acomp, v_tipo, v_sub, v_data, v_num, v_link, v_obs, 'pncp', v_ext, v_hash, v_conf)
  returning id into v_id;

  if v_tipo in ('homologacao', 'adjudicacao', 'decisao', 'ata_registro_precos', 'contrato') then
    insert into priv.agenda_propostas (empresa_id, acompanhamento_id, documento_posterior_id, data_base) values (v_emp, p_acomp, v_id, v_data);
    -- um aviso não lido por pessoa e acompanhamento (não inunda na primeira rodada); texto genérico, sem dado da compra
    insert into core.notificacoes (usuario_id, empresa_id, modulo, tipo, titulo, link)
    select distinct u.id, v_emp, 'agenda', 'ato_pncp', 'Novo ato publicado em um edital acompanhado', '/agenda/acompanhamentos/' || p_acomp
      from core.vinculos vi
      join core.usuarios u on u.id = vi.usuario_id and u.ativo and u.deleted_at is null
      join core.permissoes p on p.vinculo_id = vi.id and p.modulo = 'agenda' and p.acao = 'visualizar'
     where vi.empresa_id = v_emp and vi.ativo and vi.deleted_at is null
       and exists (select 1 from core.empresas e where e.id = v_emp and e.ativo and e.deleted_at is null)
       and not exists (select 1 from core.notificacoes n
                        where n.usuario_id = u.id and n.empresa_id = v_emp and n.tipo = 'ato_pncp' and n.lida_em is null
                          and n.link = '/agenda/acompanhamentos/' || p_acomp);
  end if;
  return 'novo';
end;
$$;
revoke all on function priv.gravar_ato_pncp(uuid, jsonb, uuid) from public;
grant execute on function priv.gravar_ato_pncp(uuid, jsonb, uuid) to vv_worker;

-- Confirmar: agenda/editar. Cria o evento como origem_prazo 'manual' e provisório (o job de prazos não sobrescreve manual). A pessoa escolhe o tipo
-- entre os de "fato" e informa a data-limite. Proposta ausente, de outra empresa ou sem permissão → P0002 (404); já decidida, tipo/data/justificativa
-- inválidos ou evento do mesmo tipo já existente → 22023 (400).
create function priv.confirmar_proposta_agenda(p_empresa uuid, p_proposta uuid, p_tipo text, p_data timestamptz, p_justificativa text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_p record;
  v_ev uuid;
  v_just text := nullif(btrim(p_justificativa), '');
begin
  select p.id, p.acompanhamento_id, p.status, p.data_base into v_p from priv.agenda_propostas p
   where p.id = p_proposta and p.empresa_id = p_empresa and p.deleted_at is null
     and exists (select 1 from priv.documentos_posteriores d where d.id = p.documento_posterior_id and d.empresa_id = p.empresa_id and d.deleted_at is null)
     and exists (select 1 from priv.acompanhamentos a where a.id = p.acompanhamento_id and a.empresa_id = p.empresa_id and a.deleted_at is null)
   for update of p;
  if not found or not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'proposta não encontrada' using errcode = 'no_data_found';
  end if;
  if v_p.status <> 'pendente' then
    raise exception 'esta proposta já foi decidida' using errcode = 'invalid_parameter_value';
  end if;
  if p_tipo is null or p_tipo not in ('resposta_administracao', 'intencao_recurso', 'razoes_recurso', 'contrarrazoes', 'regularizacao_fiscal_me_epp') then
    raise exception 'tipo de evento inválido' using errcode = 'invalid_parameter_value';
  end if;
  if p_data is null then
    raise exception 'informe a data-limite' using errcode = 'invalid_parameter_value';
  end if;
  if v_just is null or char_length(v_just) < 10 then
    raise exception 'informe a justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from priv.agenda_eventos where acompanhamento_id = v_p.acompanhamento_id and tipo = p_tipo) then
    raise exception 'já existe um evento deste tipo neste acompanhamento: ajuste-o na agenda' using errcode = 'invalid_parameter_value';
  end if;
  begin
    insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, base_data, data_limite_legal, origem_prazo, provisorio, justificativa)
    values (p_empresa, v_p.acompanhamento_id, p_tipo, v_p.data_base::timestamptz, p_data, 'manual', true, v_just)
    returning id into v_ev;
  exception when unique_violation then  -- outro evento do mesmo tipo nasceu entre a conferência e o insert
    raise exception 'já existe um evento deste tipo neste acompanhamento: ajuste-o na agenda' using errcode = 'invalid_parameter_value';
  end;
  insert into priv.agenda_evento_historico (empresa_id, evento_id, campo, antes, depois, motivo)
  values (p_empresa, v_ev, 'proposta_pncp', null, 'confirmada', v_just);
  update priv.agenda_propostas
     set status = 'confirmada', decidido_por = core.usuario_atual(), decidido_em = now(), agenda_evento_id = v_ev, tipo_evento = p_tipo
   where id = p_proposta;
  return v_ev;
end;
$$;
revoke all on function priv.confirmar_proposta_agenda(uuid, uuid, text, timestamptz, text) from public;
grant execute on function priv.confirmar_proposta_agenda(uuid, uuid, text, timestamptz, text) to vv_api;

create function priv.descartar_proposta_agenda(p_empresa uuid, p_proposta uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  select p.status into v_status from priv.agenda_propostas p
   where p.id = p_proposta and p.empresa_id = p_empresa and p.deleted_at is null
     and exists (select 1 from priv.documentos_posteriores d where d.id = p.documento_posterior_id and d.empresa_id = p.empresa_id and d.deleted_at is null)
     and exists (select 1 from priv.acompanhamentos a where a.id = p.acompanhamento_id and a.empresa_id = p.empresa_id and a.deleted_at is null)
   for update of p;
  if not found or not core.has_permission(p_empresa, 'agenda', 'editar') then
    raise exception 'proposta não encontrada' using errcode = 'no_data_found';
  end if;
  if v_status <> 'pendente' then
    raise exception 'esta proposta já foi decidida' using errcode = 'invalid_parameter_value';
  end if;
  update priv.agenda_propostas set status = 'descartada', decidido_por = core.usuario_atual(), decidido_em = now() where id = p_proposta;
end;
$$;
revoke all on function priv.descartar_proposta_agenda(uuid, uuid) from public;
grant execute on function priv.descartar_proposta_agenda(uuid, uuid) to vv_api;

-- Decisão aprovada: notificação só no app agora; push de ato do PNCP entra com o 13.3. A função do push (migration 20261103090000, intocada)
-- é substituída aqui, igual à original com a exceção do tipo 'ato_pncp'.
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

-- migrate:down
create or replace function core.enfileirar_push_notificacao()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from core.dispositivos_push d where d.usuario_id = new.usuario_id and d.revogado_em is null)
     and (select count(*) from ops.jobs j
           where j.tipo = 'push_notificacao' and j.payload ->> 'usuario_id' = new.usuario_id::text
             and j.created_at > now() - interval '1 hour') < 5 then
    perform ops.enfileirar('push_notificacao', null,
                           jsonb_build_object('notificacao_id', new.id, 'usuario_id', new.usuario_id), 'push:' || new.id);
  end if;
  return new;
end;
$$;
drop function priv.descartar_proposta_agenda(uuid, uuid), priv.confirmar_proposta_agenda(uuid, uuid, text, timestamptz, text),
  priv.gravar_ato_pncp(uuid, jsonb, uuid), ops.enfileirar_atos_pncp(uuid, date);
drop table ops.atos_pncp_checagens;
drop table priv.agenda_propostas;
delete from priv.documentos_posteriores where origem = 'pncp';
revoke select (id, empresa_id, acompanhamento_id, origem, tipo, subtipo, numero, data_ato, id_externo, deleted_at) on priv.documentos_posteriores from vv_worker;
drop index priv.documentos_posteriores_externo_uk;
alter table priv.documentos_posteriores
  drop constraint documentos_posteriores_pncp_chk,
  drop column origem, drop column id_externo, drop column hash_conteudo, drop column confianca;
