-- Fase 13 · 13.6 (Q-49): auditoria contínua de qualidade dos dados. Um job diário do worker aplica as verificações de rules/qualidade.py e grava
-- rodadas e achados. Achado com empresa_id é da empresa (quem tem relatorios/visualizar nela); sem empresa_id é da plataforma (só SUPERADMIN).
-- A API só LÊ (RLS) e marca "resolvido" por função; o worker (vv_worker) grava por coluna. O detalhe nunca leva texto livre nem PII (allowlist no
-- worker). Retenção: achado resolvido há mais de 180 dias é apagado por função e a rodada guarda só a contagem. Spec: docs/specs/fase-13.md §3.

-- migrate:up
create table ops.qualidade_rodadas (
  id            uuid primary key default core.uuid_v7(),
  iniciada_em   timestamptz not null default now(),
  concluida_em  timestamptz,
  versao_regras text not null check (char_length(versao_regras) <= 40),
  erro          text check (char_length(erro) <= 100),  -- só o tipo da exceção, nunca a mensagem
  achados       int not null default 0 check (achados >= 0),
  expurgados    int not null default 0 check (expurgados >= 0)
);

create table ops.qualidade_achados (
  id           uuid primary key default core.uuid_v7(),
  rodada_id    uuid not null references ops.qualidade_rodadas (id),
  codigo       text not null check (codigo ~ '^[a-z_]{3,60}$'),
  gravidade    text not null check (gravidade in ('baixa', 'media', 'alta')),
  empresa_id   uuid references core.empresas (id) on delete cascade,  -- nulo = achado de plataforma
  tabela       text not null check (char_length(tabela) between 3 and 80),
  registro_id  text not null check (char_length(registro_id) between 1 and 200),  -- text: job_falhando grava o tipo do job
  detalhe      jsonb not null default '{}' check (jsonb_typeof(detalhe) = 'object' and pg_column_size(detalhe) <= 2048),
  created_at   timestamptz not null default now(),
  resolvido_em timestamptz,
  resolvido_por uuid references core.usuarios (id),
  nota         text check (char_length(nota) <= 500)
);
-- CA-4: rodada repetida não duplica o achado aberto (nulls not distinct: o de plataforma também).
create unique index qualidade_achados_aberto_uk on ops.qualidade_achados (codigo, empresa_id, tabela, registro_id) nulls not distinct where resolvido_em is null;
create index qualidade_achados_empresa_idx on ops.qualidade_achados (empresa_id) where empresa_id is not null;
create index qualidade_achados_rodada_idx on ops.qualidade_achados (rodada_id);

alter table ops.qualidade_rodadas enable row level security;
alter table ops.qualidade_achados enable row level security;
create policy qualidade_rodadas_select on ops.qualidade_rodadas for select to vv_api using ((select core.is_superadmin()));
create policy qualidade_achados_select on ops.qualidade_achados for select to vv_api
  using (case when empresa_id is null then (select core.is_superadmin()) else core.has_permission(empresa_id, 'relatorios', 'visualizar') end);

grant select on ops.qualidade_rodadas, ops.qualidade_achados to vv_api;
-- Worker: insere e atualiza só as colunas da auditoria (nota e resolvido_por ficam para a função de quem resolve).
grant select, insert on ops.qualidade_rodadas to vv_worker;
grant update (concluida_em, erro, achados) on ops.qualidade_rodadas to vv_worker;
grant select on ops.qualidade_achados to vv_worker;
grant insert (rodada_id, codigo, gravidade, empresa_id, tabela, registro_id, detalhe) on ops.qualidade_achados to vv_worker;
grant update (rodada_id, gravidade, detalhe, resolvido_em) on ops.qualidade_achados to vv_worker;

-- Leituras que o job precisa e o worker ainda não tinha, por coluna.
grant select (id, empresa_id, produto_id, versao_ficha, valida_ate, situacao, data_emissao) on priv.fichas_tecnicas to vv_worker;
grant select (tipo, status, updated_at) on ops.jobs to vv_worker;

-- Achado resolvido não reabre (nem pelo worker, que tem update em resolvido_em): reaparecendo, nasce outro achado.
create function ops.achado_nao_reabre() returns trigger language plpgsql set search_path = '' as $$
begin
  if old.resolvido_em is not null and new.resolvido_em is null then
    raise exception 'achado resolvido não reabre' using errcode = 'invalid_parameter_value';
  end if;
  return new;
end;
$$;
create trigger qualidade_achados_nao_reabre before update on ops.qualidade_achados for each row execute function ops.achado_nao_reabre();

-- Marcar resolvido: relatorios/editar na empresa do achado (SUPERADMIN para achado de plataforma). Ausente, de outra empresa ou sem permissão
-- → P0002 (404); já resolvido ou nota grande → 22023 (400).
create function ops.resolver_achado_qualidade(p_id uuid, p_nota text default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  v_resolvido timestamptz;
begin
  select empresa_id, resolvido_em into v_empresa, v_resolvido from ops.qualidade_achados where id = p_id for update;
  if not found
     or (v_empresa is null and not core.is_superadmin())
     or (v_empresa is not null and not core.has_permission(v_empresa, 'relatorios', 'editar')) then
    raise exception 'achado não encontrado' using errcode = 'no_data_found';
  end if;
  if v_resolvido is not null then
    raise exception 'achado já resolvido' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(coalesce(p_nota, '')) > 500 then
    raise exception 'a nota passa de 500 caracteres' using errcode = 'invalid_parameter_value';
  end if;
  update ops.qualidade_achados set resolvido_em = now(), resolvido_por = core.usuario_atual(), nota = nullif(btrim(p_nota), '') where id = p_id;
end;
$$;
revoke all on function ops.resolver_achado_qualidade(uuid, text) from public;
grant execute on function ops.resolver_achado_qualidade(uuid, text) to vv_api;

-- Retenção (pergunta 7): apaga achado resolvido há mais de p_dias e soma na rodada de origem. Devolve quantos apagou.
create function ops.expurgar_achados_qualidade(p_dias int default 180)
returns int
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_n int;
begin
  with del as (
    delete from ops.qualidade_achados where resolvido_em < now() - make_interval(days => p_dias) returning rodada_id
  ), por_rodada as (
    select rodada_id, count(*)::int as n from del group by rodada_id
  ), atu as (
    update ops.qualidade_rodadas r set expurgados = r.expurgados + p.n from por_rodada p where r.id = p.rodada_id returning p.n
  )
  select coalesce(sum(n), 0)::int into v_n from atu;
  return v_n;
end;
$$;
revoke all on function ops.expurgar_achados_qualidade(int) from public;
grant execute on function ops.expurgar_achados_qualidade(int) to vv_worker;

-- Um job por dia (idempotente pela chave do dia).
create function ops.enfileirar_qualidade(p_hoje date)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform ops.enfileirar('auditoria_qualidade', null, jsonb_build_object('data', p_hoje), 'qualidade:' || p_hoje);
end;
$$;
revoke all on function ops.enfileirar_qualidade(date) from public;
grant execute on function ops.enfileirar_qualidade(date) to vv_worker;

-- migrate:down
drop table ops.qualidade_achados, ops.qualidade_rodadas;
drop function ops.enfileirar_qualidade(date), ops.achado_nao_reabre(), ops.expurgar_achados_qualidade(int), ops.resolver_achado_qualidade(uuid, text);
revoke select (id, empresa_id, produto_id, versao_ficha, valida_ate, situacao, data_emissao) on priv.fichas_tecnicas from vv_worker;
revoke select (tipo, status, updated_at) on ops.jobs from vv_worker;
