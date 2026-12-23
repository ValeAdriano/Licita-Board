-- Fase 08 §8 (8.4) · Declarações exigidas pelo edital, uma por documento. A pessoa cola o texto OFICIAL do anexo e marca onde entram os dados
-- ({{empresa}}, {{cnpj}}...): o sistema não traz texto jurídico próprio. RASCUNHO -> APROVADA (reautenticação) -> FINAL (docx e PDF com hash, imutável).

-- migrate:up
create table priv.declaracoes (
  id                 uuid primary key default core.uuid_v7(),
  empresa_id         uuid not null references core.empresas (id) on delete cascade,
  acompanhamento_id  uuid not null,
  titulo             text not null check (char_length(titulo) between 3 and 200),
  texto              text not null check (char_length(texto) between 10 and 20000),
  origem             text check (char_length(origem) <= 200),  -- de onde veio no edital: anexo e página
  representante_id   uuid,
  local_assinatura   text check (char_length(local_assinatura) <= 120),
  status             text not null default 'rascunho' check (status in ('rascunho', 'aprovada', 'final')),
  texto_final        text,  -- com os dados preenchidos, congelado na aprovação: é o que vai para o documento
  aprovado_por       uuid references core.usuarios (id),
  aprovado_em        timestamptz,
  arquivo_chave      text,
  arquivo_sha256     text check (arquivo_sha256 ~ '^[0-9a-f]{64}$'),
  arquivo_pdf_chave  text,
  arquivo_pdf_sha256 text check (arquivo_pdf_sha256 ~ '^[0-9a-f]{64}$'),
  gerado_em          timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  created_by         uuid default core.usuario_atual(),
  deleted_at         timestamptz,
  foreign key (acompanhamento_id, empresa_id) references priv.acompanhamentos (id, empresa_id) on delete cascade,
  foreign key (representante_id, empresa_id) references core.representantes (id, empresa_id),
  check ((status = 'rascunho') = (aprovado_em is null) and (aprovado_por is null) = (aprovado_em is null) and (texto_final is null) = (aprovado_em is null)),
  check (status <> 'final' or (arquivo_chave is not null and arquivo_sha256 is not null)),
  unique (id, empresa_id)
);
create index declaracoes_acomp_idx on priv.declaracoes (acompanhamento_id) where deleted_at is null;
create index declaracoes_empresa_idx on priv.declaracoes (empresa_id);

create function priv.declaracoes_final_imutavel() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.status = 'final' then
    raise exception 'declaração final é imutável: crie uma nova a partir dela' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;
create trigger declaracoes_final_imutavel before update on priv.declaracoes for each row execute function priv.declaracoes_final_imutavel();
create trigger declaracoes_updated_at before update on priv.declaracoes for each row execute function core.set_updated_at();
create trigger declaracoes_audit after insert or update on priv.declaracoes for each row execute function audit.registrar('empresa_id', 'texto,texto_final');  -- a pessoa pode colar dado pessoal no texto
alter table priv.declaracoes enable always trigger declaracoes_audit;

alter table priv.declaracoes enable row level security;
create policy declaracoes_select on priv.declaracoes for select to vv_api using (core.has_permission(empresa_id, 'propostas', 'visualizar'));
grant select on priv.declaracoes to vv_api;
-- Worker: lê o que vai para o documento e grava só o documento.
grant select (id, empresa_id, acompanhamento_id, titulo, status, texto_final, aprovado_em) on priv.declaracoes to vv_worker;
grant update (status, arquivo_chave, arquivo_sha256, arquivo_pdf_chave, arquivo_pdf_sha256, gerado_em) on priv.declaracoes to vv_worker;

-- O texto completo (dados, local, data e assinatura), o que ainda impede a aprovação e a versão do que se está lendo, que a aprovação confere.
-- Aprovada ou final: o texto congelado.
create function priv.montar_declaracao(p_empresa uuid, p_id uuid)
returns table (texto text, pendencias text[], versao text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v record;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_campos jsonb;
  v_campo text;
begin
  if not core.has_permission(p_empresa, 'propostas', 'visualizar') then
    return;
  end if;
  select d.titulo, d.texto as original, d.texto_final, d.representante_id, d.local_assinatura, e.razao_social, e.cnpj, r.nome as rep_nome, r.cargo as rep_cargo,
         o.razao_social as orgao, ed.numero_edital, ed.processo, ed.modalidade, ed.objeto, (a.data_abertura at time zone 'America/Sao_Paulo')::date as sessao
    into v
    from priv.declaracoes d
    join core.empresas e on e.id = d.empresa_id
    join priv.acompanhamentos a on a.id = d.acompanhamento_id and a.deleted_at is null
    join pub.editais ed on ed.id = a.edital_id
    join pub.orgaos o on o.id = ed.orgao_id
    left join core.representantes r on r.id = d.representante_id and r.empresa_id = d.empresa_id
   where d.id = p_id and d.empresa_id = p_empresa and d.deleted_at is null;
  if not found then
    return;
  end if;
  pendencias := '{}';
  if v.texto_final is not null then
    texto := v.texto_final;
    return next;
    return;
  end if;
  v_campos := jsonb_build_object(
    'empresa', v.razao_social, 'cnpj', regexp_replace(v.cnpj, '^(.{2})(.{3})(.{3})(.{4})(.{2})$', '\1.\2.\3/\4-\5'),
    'representante', v.rep_nome, 'cargo', v.rep_cargo, 'orgao', v.orgao, 'edital', v.numero_edital, 'processo', v.processo, 'modalidade', v.modalidade,
    'objeto', v.objeto, 'local', v.local_assinatura,
    'data', extract(day from v_hoje)::int || ' de ' || (array['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'])[extract(month from v_hoje)::int] || ' de ' || extract(year from v_hoje)::int);
  texto := regexp_replace(v.original, '\{\{\s*([^{}]*?)\s*\}\}', '{{\1}}', 'g');
  if position('{{data}}' in texto) = 0 then
    texto := texto || E'\n\n{{local}}, {{data}}.';
  end if;
  if texto !~ '(^|\n)[ \t]*_{5,}[ \t\r]*(\n|$)' then  -- só uma linha inteira de sublinhado é assinatura; "CPF nº ____" é lacuna
    texto := texto || E'\n\n\n______________________________\n{{representante}}' || case when v.rep_cargo is not null then ' · {{cargo}}' else '' end || E'\n{{empresa}} · CNPJ {{cnpj}}';
  end if;
  if regexp_replace(texto, '\{\{[^{}]*\}\}', '', 'g') ~ '[{}]' then
    pendencias := pendencias || 'há chave solta no texto: use {{campo}}'::text;
  end if;
  for v_campo in select distinct m[1] from regexp_matches(texto, '\{\{([^{}]*)\}\}', 'g') m order by 1 loop
    if not v_campos ? v_campo then
      pendencias := pendencias || ('campo desconhecido no texto: {{' || left(v_campo, 60) || '}}');
    elsif nullif(btrim(v_campos ->> v_campo), '') is null then
      if v.representante_id is not null or v_campo not in ('representante', 'cargo') then  -- sem assinante, a pendência é a de baixo
        pendencias := pendencias || ('falta preencher: ' || v_campo);
      end if;
    else
      -- dado do edital ou do cadastro com chaves não vira outro campo
      texto := replace(texto, '{{' || v_campo || '}}', translate(v_campos ->> v_campo, '{}', '()'));
    end if;
  end loop;
  if v.representante_id is null then
    pendencias := pendencias || 'escolha quem assina'::text;
  elsif not core.signatario_valido(v.representante_id, coalesce(v.sessao, v_hoje), 'assinar_declaracoes') then
    pendencias := pendencias || 'quem assina não tem poder válido para assinar declarações na data da sessão'::text;
  end if;
  versao := md5(jsonb_build_array(v.titulo, v.representante_id, texto)::text);
  return next;
end;
$$;

-- Cria (p_id nulo) ou edita um rascunho.
create function priv.salvar_declaracao(p_empresa uuid, p_acomp uuid, p_id uuid, p_titulo text, p_texto text, p_origem text, p_representante uuid, p_local text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_status text;
begin
  if not core.has_permission(p_empresa, 'propostas', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if p_representante is not null and not exists (select 1 from core.representantes where id = p_representante and empresa_id = p_empresa and ativo and deleted_at is null) then
    raise exception 'representante não encontrado' using errcode = 'invalid_parameter_value';
  end if;
  if p_id is null then
    perform 1 from priv.acompanhamentos where id = p_acomp and empresa_id = p_empresa and deleted_at is null for update;
    if not found then
      raise exception 'não encontrado' using errcode = 'no_data_found';
    end if;
    if (select count(*) from priv.declaracoes where acompanhamento_id = p_acomp and deleted_at is null) >= 100 then
      raise exception 'limite de 100 declarações por edital' using errcode = 'invalid_parameter_value';
    end if;
    insert into priv.declaracoes (empresa_id, acompanhamento_id, titulo, texto, origem, representante_id, local_assinatura)
    values (p_empresa, p_acomp, btrim(p_titulo), btrim(p_texto), nullif(btrim(p_origem), ''), p_representante, nullif(btrim(p_local), ''))
    returning id into v_id;
    return v_id;
  end if;
  select status into v_status from priv.declaracoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if v_status <> 'rascunho' then
    raise exception 'só se edita um rascunho' using errcode = 'invalid_parameter_value';
  end if;
  update priv.declaracoes set titulo = btrim(p_titulo), texto = btrim(p_texto), origem = nullif(btrim(p_origem), ''), representante_id = p_representante, local_assinatura = nullif(btrim(p_local), '')
   where id = p_id;
  return p_id;
end;
$$;

-- p_versao: a do texto que a pessoa leu. Se alguém mudou o rascunho (ou o edital foi retificado) depois disso, não aprova.
create function priv.aprovar_declaracao(p_empresa uuid, p_id uuid, p_versao text, p_step_up uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_montada record;
begin
  if not core.has_permission(p_empresa, 'propostas', 'aprovar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select status into v_status from priv.declaracoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if v_status <> 'rascunho' then
    raise exception 'só se aprova um rascunho' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_montada from priv.montar_declaracao(p_empresa, p_id);
  if v_montada.texto is null or cardinality(v_montada.pendencias) > 0 then
    raise exception 'a declaração tem pendências' using errcode = 'invalid_parameter_value';
  end if;
  if v_montada.versao is distinct from p_versao then
    raise exception 'o texto mudou depois que você abriu: confira de novo' using errcode = 'invalid_parameter_value';
  end if;
  perform core.exigir_step_up(p_step_up, 'proposta_final', p_empresa, 'declaracao:' || p_id);
  update priv.declaracoes set status = 'aprovada', texto_final = v_montada.texto, aprovado_por = core.usuario_atual(), aprovado_em = now() where id = p_id;
  perform ops.enfileirar('gerar_declaracao', p_empresa, jsonb_build_object('declaracao_id', p_id), 'declaracao:' || p_id || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'));
end;
$$;

-- Enquanto o documento não saiu dá para voltar atrás (e pedir de novo, se a geração falhou).
create function priv.devolver_declaracao(p_empresa uuid, p_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if not core.has_permission(p_empresa, 'propostas', 'editar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select status into v_status from priv.declaracoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if v_status <> 'aprovada' then
    raise exception 'só se devolve uma declaração aprovada e ainda sem documento' using errcode = 'invalid_parameter_value';
  end if;
  update priv.declaracoes set status = 'rascunho', texto_final = null, aprovado_por = null, aprovado_em = null where id = p_id;
end;
$$;

create function priv.duplicar_declaracao(p_empresa uuid, p_id uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v record;
begin
  select * into v from priv.declaracoes where id = p_id and empresa_id = p_empresa and deleted_at is null;
  if not found or not core.has_permission(p_empresa, 'propostas', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  -- representante inativo não acompanha a cópia: a pessoa escolhe outro
  return priv.salvar_declaracao(p_empresa, v.acompanhamento_id, null, v.titulo, v.texto, v.origem,
                                (select id from core.representantes where id = v.representante_id and ativo and deleted_at is null), v.local_assinatura);
end;
$$;

create function priv.excluir_declaracao(p_empresa uuid, p_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
begin
  if not core.has_permission(p_empresa, 'propostas', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select status into v_status from priv.declaracoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  if v_status <> 'rascunho' then
    raise exception 'só se exclui um rascunho' using errcode = 'invalid_parameter_value';
  end if;
  update priv.declaracoes set deleted_at = now() where id = p_id;
end;
$$;
revoke all on function priv.montar_declaracao(uuid, uuid), priv.salvar_declaracao(uuid, uuid, uuid, text, text, text, uuid, text), priv.aprovar_declaracao(uuid, uuid, text, uuid),
  priv.devolver_declaracao(uuid, uuid), priv.duplicar_declaracao(uuid, uuid), priv.excluir_declaracao(uuid, uuid) from public;
grant execute on function priv.montar_declaracao(uuid, uuid), priv.salvar_declaracao(uuid, uuid, uuid, text, text, text, uuid, text), priv.aprovar_declaracao(uuid, uuid, text, uuid),
  priv.devolver_declaracao(uuid, uuid), priv.duplicar_declaracao(uuid, uuid), priv.excluir_declaracao(uuid, uuid) to vv_api;

-- migrate:down
drop function priv.excluir_declaracao(uuid, uuid), priv.duplicar_declaracao(uuid, uuid), priv.devolver_declaracao(uuid, uuid), priv.aprovar_declaracao(uuid, uuid, text, uuid),
  priv.salvar_declaracao(uuid, uuid, uuid, text, text, text, uuid, text), priv.montar_declaracao(uuid, uuid);
delete from ops.jobs where tipo = 'gerar_declaracao';
drop table priv.declaracoes;
drop function priv.declaracoes_final_imutavel();
