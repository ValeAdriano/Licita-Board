-- Fase 07 · bloco 7.4 (spec 07 §9): cenários de preço (inicial, alvo, mínimo autorizado e pós-negociação) e empate ficto.
-- Cenário é o MESMO cálculo da precificação com outro preço unitário: os custos continuam só em priv.precificacoes/preco_linhas. A API grava o
-- preço informado; quem calcula é o worker (rules/precos.py). O mínimo autorizado é limite interno: o sistema não dá lance (regra 17).
-- ⚖️ O percentual do empate ficto é parâmetro de cada precificação; sem ele o resultado é "não parametrizado".

-- migrate:up
alter table priv.precificacoes
  add column percentual_empate_pct   numeric(9, 4) check (percentual_empate_pct >= 0 and percentual_empate_pct <= 100),
  add column base_disputa            text not null default 'unitario' check (base_disputa in ('unitario', 'total')),
  add column hash_insumos            text check (hash_insumos ~ '^[0-9a-f]{64}$'),
  add column cenarios_fora_de_ordem  boolean not null default false;

create table priv.cenarios_preco (
  id                      uuid primary key default core.uuid_v7(),
  empresa_id              uuid not null references core.empresas (id) on delete cascade,
  precificacao_id         uuid not null,
  tipo                    text not null check (tipo in ('inicial', 'alvo', 'minimo_autorizado', 'pos_negociacao')),
  preco_informado_unit    numeric(18, 6) not null check (preco_informado_unit >= 0),
  origem                  text not null default 'manual' check (origem in ('manual', 'preco_aprovado', 'resultado')),
  observacao              text check (char_length(observacao) <= 500),
  melhor_oferta           numeric(18, 6) check (melhor_oferta >= 0),  -- na base da disputa (unitário ou total), informada pela pessoa
  -- resultado (só o worker grava)
  preco_unit              numeric(18, 6),
  total                   numeric(18, 4),
  margem_bruta_pct        numeric(12, 4),
  margem_liquida_pct      numeric(12, 4),
  diferenca_estimado_pct  numeric(12, 4),
  abaixo_do_minimo        boolean,
  abaixo_do_autorizado    boolean,
  risco_inexequivel       text check (risco_inexequivel in ('OK', 'RISCO', 'NAO_PARAMETRIZADO')),
  empate_ficto            text check (empate_ficto in ('nao_me_epp', 'sem_melhor_oferta', 'nao_parametrizado', 'com_direito', 'sem_direito')),
  empate_limite_unit      numeric(18, 6),
  cobre_melhor_oferta     boolean,
  hash_insumos            text check (hash_insumos ~ '^[0-9a-f]{64}$'),
  erro_calculo            text check (char_length(erro_calculo) <= 300),
  calculado_em            timestamptz,
  -- aprovação (só o mínimo autorizado)
  justificativa_abaixo    text check (char_length(justificativa_abaixo) <= 1000),
  aprovado_por            uuid references core.usuarios (id),
  aprovado_em             timestamptz,
  aprovacao_derrubada     boolean not null default false,  -- estava aprovado e um insumo mudou
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  created_by              uuid default core.usuario_atual(),
  deleted_at              timestamptz,
  foreign key (precificacao_id, empresa_id) references priv.precificacoes (id, empresa_id) on delete cascade,
  unique (id, empresa_id),
  check ((aprovado_por is null) = (aprovado_em is null)),
  check (aprovado_em is null or tipo = 'minimo_autorizado'),
  check (melhor_oferta is null or tipo <> 'inicial'),
  check ((origem = 'preco_aprovado' and tipo = 'inicial') or (origem = 'resultado' and tipo = 'pos_negociacao') or origem = 'manual')
);
create unique index cenarios_preco_uk on priv.cenarios_preco (precificacao_id, tipo) where deleted_at is null;
create index cenarios_preco_empresa_idx on priv.cenarios_preco (empresa_id);

alter table priv.cenarios_preco enable row level security;
create policy cenarios_preco_select on priv.cenarios_preco for select to vv_api
  using (deleted_at is null and core.has_permission(empresa_id, 'precos', 'ver_custos_margens'));
grant select on priv.cenarios_preco to vv_api;  -- escrita só pelas funções abaixo
grant select on priv.cenarios_preco to vv_worker;
grant update (preco_unit, total, margem_bruta_pct, margem_liquida_pct, diferenca_estimado_pct, abaixo_do_minimo, abaixo_do_autorizado, risco_inexequivel,
              empate_ficto, empate_limite_unit, cobre_melhor_oferta, hash_insumos, erro_calculo, calculado_em, justificativa_abaixo, aprovado_por, aprovado_em,
              aprovacao_derrubada, updated_at) on priv.cenarios_preco to vv_worker;
grant update (hash_insumos, cenarios_fora_de_ordem) on priv.precificacoes to vv_worker;
create trigger cenarios_preco_updated_at before update on priv.cenarios_preco for each row execute function core.set_updated_at();
create trigger cenarios_preco_audit after insert or update on priv.cenarios_preco for each row execute function audit.registrar();
alter table priv.cenarios_preco enable always trigger cenarios_preco_audit;

-- Um insumo mudou (interna): o resultado gravado deixa de valer NA HORA, não só quando o worker recalcular. Sem isso dava para aprovar o número
-- antigo enquanto o recálculo estava na fila.
create function priv.invalidar_preco(p_empresa uuid, p_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update priv.precificacoes set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null, calculado_em = null
   where id = p_id and empresa_id = p_empresa;
  update priv.cenarios_preco
     set aprovacao_derrubada = aprovacao_derrubada or aprovado_em is not null, aprovado_por = null, aprovado_em = null, justificativa_abaixo = null,
         calculado_em = null
   where precificacao_id = p_id and empresa_id = p_empresa and deleted_at is null;
  select priv.recalcular_preco(p_empresa, p_id);
$$;

create function priv.tem_proposta_final(p_precificacao uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from priv.precificacoes p
      join priv.participacoes pa on pa.id = p.participacao_id
      join priv.propostas pr on pr.acompanhamento_id = pa.acompanhamento_id and pr.empresa_id = p.empresa_id
     where p.id = p_precificacao and pr.status = 'final' and pr.deleted_at is null)
$$;
create function priv.preco_do_resultado(p_valor numeric, p_base text, p_quantidade numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$ select case p_base when 'total' then round(p_valor / p_quantidade, 6) else p_valor end $$;
revoke all on function priv.invalidar_preco(uuid, uuid), priv.tem_proposta_final(uuid), priv.preco_do_resultado(numeric, text, numeric) from public;

drop function priv.salvar_parametros_preco(uuid, uuid, numeric, numeric, numeric, int, text, numeric, numeric, boolean, text);
create function priv.salvar_parametros_preco(
  p_empresa uuid, p_id uuid, p_quantidade numeric, p_margem_desejada numeric, p_margem_minima numeric, p_casas int, p_arredondamento text,
  p_preco_proposto numeric, p_limite_inexequivel numeric, p_me_epp boolean, p_modalidade text,
  p_percentual_empate numeric, p_base_disputa text
) returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_antes record;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select base_disputa, quantidade, participacao_id into v_antes from priv.precificacoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  update priv.precificacoes
     set quantidade = p_quantidade, margem_desejada_pct = p_margem_desejada, margem_minima_pct = p_margem_minima, casas_unitario = p_casas,
         arredondamento = p_arredondamento, preco_proposto_unit = p_preco_proposto, limite_inexequivel_pct = p_limite_inexequivel,
         me_epp = coalesce(p_me_epp, false), modalidade_empate = p_modalidade,
         percentual_empate_pct = p_percentual_empate, base_disputa = p_base_disputa
   where id = p_id and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  if v_antes.base_disputa <> p_base_disputa then  -- "100 por unidade" não pode virar "100 no total": a pessoa informa de novo
    update priv.cenarios_preco set melhor_oferta = null where precificacao_id = p_id and empresa_id = p_empresa and deleted_at is null and melhor_oferta is not null;
  end if;
  if v_antes.base_disputa <> p_base_disputa or v_antes.quantidade <> p_quantidade then  -- o unitário tirado do resultado depende das duas
    update priv.cenarios_preco c set preco_informado_unit = priv.preco_do_resultado(r.valor_final, p_base_disputa, p_quantidade)
      from priv.resultados_item r
     where c.precificacao_id = p_id and c.empresa_id = p_empresa and c.deleted_at is null and c.origem = 'resultado'
       and r.participacao_id = v_antes.participacao_id and r.empresa_id = p_empresa and r.valor_final is not null;
  end if;
  perform priv.invalidar_preco(p_empresa, p_id);
end;
$$;

create or replace function priv.adicionar_linha_preco(p_empresa uuid, p_id uuid, p_nome text, p_tipo text, p_categoria text, p_forma text, p_valor numeric, p_percentual numeric)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_linha uuid;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from priv.precificacoes where id = p_id and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  insert into priv.preco_linhas (empresa_id, precificacao_id, nome, tipo, categoria, forma, valor, percentual)
  values (p_empresa, p_id, btrim(p_nome), p_tipo, p_categoria, p_forma, p_valor, p_percentual) returning id into v_linha;
  perform priv.invalidar_preco(p_empresa, p_id);
  return v_linha;
end;
$$;

create or replace function priv.remover_linha_preco(p_empresa uuid, p_linha uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_prec uuid;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  update priv.preco_linhas set deleted_at = now() where id = p_linha and empresa_id = p_empresa and deleted_at is null returning precificacao_id into v_prec;
  if not found then
    raise exception 'linha não encontrada' using errcode = 'no_data_found';
  end if;
  perform priv.invalidar_preco(p_empresa, v_prec);
end;
$$;

-- p_preco_unit: o preço que a pessoa viu na tela. Se outro usuário mudou o preço nesse meio-tempo, a aprovação é recusada.
drop function priv.aprovar_preco(uuid, uuid, text, uuid);
create function priv.aprovar_preco(p_empresa uuid, p_id uuid, p_justificativa text, p_step_up uuid, p_preco_unit numeric default null)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v record;
begin
  -- quem não vê custos aprovaria às cegas
  if not (core.has_permission(p_empresa, 'precos', 'aprovar') and core.has_permission(p_empresa, 'precos', 'ver_custos_margens')) then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select calculado_em, erro_calculo, abaixo_do_minimo, preco_final_unit into v from priv.precificacoes where id = p_id and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  if v.calculado_em is null or v.erro_calculo is not null then
    raise exception 'só se aprova um preço calculado sem erro' using errcode = 'invalid_parameter_value';
  end if;
  if p_preco_unit is not null and p_preco_unit is distinct from v.preco_final_unit then
    raise exception 'o preço mudou desde que você abriu a tela: confira e aprove de novo' using errcode = 'invalid_parameter_value';
  end if;
  if v.abaixo_do_minimo and char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'preço abaixo do mínimo exige justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  if v.abaixo_do_minimo then
    perform core.exigir_step_up(p_step_up, 'preco_abaixo_minimo', p_empresa, 'preco:' || p_id);
  end if;
  update priv.precificacoes
     set aprovado_por = core.usuario_atual(), aprovado_em = now(), justificativa_abaixo = case when v.abaixo_do_minimo then btrim(p_justificativa) end
   where id = p_id;
  -- o cenário inicial É o preço aprovado; o que a pessoa digitou por cima fica, e proposta final trava o inicial
  if v.preco_final_unit is not null and not priv.tem_proposta_final(p_id) then
    insert into priv.cenarios_preco (empresa_id, precificacao_id, tipo, preco_informado_unit, origem)
    values (p_empresa, p_id, 'inicial', v.preco_final_unit, 'preco_aprovado')
    on conflict (precificacao_id, tipo) where deleted_at is null
    do update set preco_informado_unit = excluded.preco_informado_unit, calculado_em = null where cenarios_preco.origem = 'preco_aprovado';
    perform priv.recalcular_preco(p_empresa, p_id);
  end if;
end;
$$;

-- Sem permissão, alheio ou inexistente: P0002 (404); validação e estado: 22023 (400).
-- p_origem 'resultado' (pós-negociação): o preço vem do valor final registrado na disputa, nunca do chamador; a pessoa confirma ao pedir.
create function priv.salvar_cenario_preco(p_empresa uuid, p_precificacao uuid, p_tipo text, p_preco_unit numeric, p_origem text, p_melhor_oferta numeric, p_observacao text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  p record;
  v_preco numeric := p_preco_unit;
  v_id uuid;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select participacao_id, quantidade, base_disputa into p from priv.precificacoes
   where id = p_precificacao and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  if p_origem not in ('manual', 'resultado') or (p_origem = 'resultado' and p_tipo is distinct from 'pos_negociacao') then
    raise exception 'origem inválida para este cenário' using errcode = 'invalid_parameter_value';
  end if;
  if p_origem = 'resultado' then
    select priv.preco_do_resultado(r.valor_final, p.base_disputa, p.quantidade) into v_preco
      from priv.resultados_item r where r.participacao_id = p.participacao_id and r.empresa_id = p_empresa and core.has_permission(p_empresa, 'agenda', 'visualizar');
  end if;
  if v_preco is null then
    raise exception '%', case when p_origem = 'resultado' then 'o resultado da disputa ainda não tem valor final' else 'informe o preço' end using errcode = 'invalid_parameter_value';
  end if;
  if p_tipo = 'inicial' and priv.tem_proposta_final(p_precificacao) then
    raise exception 'já existe proposta final: o preço inicial não muda mais' using errcode = 'invalid_parameter_value';
  end if;
  insert into priv.cenarios_preco (empresa_id, precificacao_id, tipo, preco_informado_unit, origem, melhor_oferta, observacao)
  values (p_empresa, p_precificacao, p_tipo, v_preco, p_origem, p_melhor_oferta, nullif(btrim(p_observacao), ''))
  on conflict (precificacao_id, tipo) where deleted_at is null
  do update set preco_informado_unit = excluded.preco_informado_unit, origem = excluded.origem, melhor_oferta = excluded.melhor_oferta, observacao = excluded.observacao,
                calculado_em = null, aprovado_por = null, aprovado_em = null, justificativa_abaixo = null, aprovacao_derrubada = false
  returning id into v_id;
  perform priv.recalcular_preco(p_empresa, p_precificacao);
  return v_id;
end;
$$;

create function priv.aprovar_cenario_minimo(p_empresa uuid, p_cenario uuid, p_preco_unit numeric, p_justificativa text, p_step_up uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  c record;
  v_hash text;
begin
  if not (core.has_permission(p_empresa, 'precos', 'aprovar') and core.has_permission(p_empresa, 'precos', 'ver_custos_margens')) then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  -- trava a precificação antes do cenário: a mesma ordem de quem muda insumo e do worker
  select p.hash_insumos into v_hash from priv.precificacoes p
   where p.id = (select precificacao_id from priv.cenarios_preco where id = p_cenario and empresa_id = p_empresa) and p.deleted_at is null for update;
  select * into c from priv.cenarios_preco where id = p_cenario and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'cenário não encontrado' using errcode = 'no_data_found';
  end if;
  if c.tipo <> 'minimo_autorizado' then
    raise exception 'só o mínimo autorizado é aprovado' using errcode = 'invalid_parameter_value';
  end if;
  if c.calculado_em is null or c.erro_calculo is not null or c.hash_insumos is distinct from v_hash then
    raise exception 'só se aprova um cenário calculado, sem erro e com os custos atuais' using errcode = 'invalid_parameter_value';
  end if;
  if p_preco_unit is distinct from c.preco_unit then  -- aprova o número que viu, não o que outro usuário acabou de salvar
    raise exception 'o mínimo mudou desde que você abriu a tela: confira e aprove de novo' using errcode = 'invalid_parameter_value';
  end if;
  if c.abaixo_do_minimo then
    if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
      raise exception 'mínimo autorizado abaixo do preço mínimo exige justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
    end if;
    perform core.exigir_step_up(p_step_up, 'preco_abaixo_minimo', p_empresa, 'cenario:' || p_cenario);
  end if;
  update priv.cenarios_preco
     set aprovado_por = core.usuario_atual(), aprovado_em = now(), aprovacao_derrubada = false,
         justificativa_abaixo = case when c.abaixo_do_minimo then btrim(p_justificativa) end
   where id = p_cenario;
  -- os outros cenários passam a comparar com o novo piso: até lá, sem número (o do piso fica, senão ele sumiria para quem opera a sessão)
  update priv.cenarios_preco set calculado_em = null where precificacao_id = c.precificacao_id and tipo <> 'minimo_autorizado' and deleted_at is null;
  perform priv.recalcular_preco(p_empresa, c.precificacao_id);
end;
$$;

create function priv.remover_cenario_preco(p_empresa uuid, p_cenario uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_prec uuid;
  v_tipo text;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  update priv.cenarios_preco set deleted_at = now(), aprovado_por = null, aprovado_em = null
   where id = p_cenario and empresa_id = p_empresa and deleted_at is null returning precificacao_id, tipo into v_prec, v_tipo;
  if not found then
    raise exception 'cenário não encontrado' using errcode = 'no_data_found';
  end if;
  if v_tipo = 'inicial' and priv.tem_proposta_final(v_prec) then
    raise exception 'já existe proposta final: o preço inicial não muda mais' using errcode = 'invalid_parameter_value';
  end if;
  update priv.cenarios_preco set calculado_em = null where precificacao_id = v_prec and tipo <> 'minimo_autorizado' and deleted_at is null;
  perform priv.recalcular_preco(p_empresa, v_prec);
end;
$$;

create function priv.pode_ver_piso(p_empresa uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select core.has_permission(p_empresa, 'precos', 'ver_custos_margens')
      or (core.has_permission(p_empresa, 'precos', 'visualizar')
          and not exists (select 1 from core.vinculos v where v.empresa_id = p_empresa and v.usuario_id = core.usuario_atual() and v.deleted_at is null and v.papel in ('JURIDICO', 'CLIENTE')))
$$;

-- Só o número do piso aprovado, para quem opera a sessão sem ver custos nem margens. Vazio se não há piso aprovado. JURIDICO e CLIENTE não leem
-- (spec 07 §9.5), mesmo com precos/visualizar. Vale só a precificação que a tela mostra (a mais antiga): outra, criada em paralelo, não vira piso.
create function priv.piso_autorizado(p_empresa uuid, p_participacao uuid)
returns table (piso_unit numeric, piso_total numeric, base text, aprovado_em timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not priv.pode_ver_piso(p_empresa)
     or not exists (select 1 from priv.participacoes where id = p_participacao and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  return query
    select c.preco_unit, c.total, p.base_disputa, c.aprovado_em
      from (select * from priv.precificacoes where participacao_id = p_participacao and empresa_id = p_empresa and deleted_at is null order by created_at limit 1) p
      join priv.cenarios_preco c on c.precificacao_id = p.id and c.empresa_id = p.empresa_id
     where c.deleted_at is null and c.tipo = 'minimo_autorizado' and c.aprovado_em is not null and c.calculado_em is not null;
end;
$$;

revoke all on function priv.salvar_parametros_preco(uuid, uuid, numeric, numeric, numeric, int, text, numeric, numeric, boolean, text, numeric, text),
  priv.salvar_cenario_preco(uuid, uuid, text, numeric, text, numeric, text), priv.aprovar_cenario_minimo(uuid, uuid, numeric, text, uuid),
  priv.aprovar_preco(uuid, uuid, text, uuid, numeric), priv.remover_cenario_preco(uuid, uuid), priv.pode_ver_piso(uuid), priv.piso_autorizado(uuid, uuid) from public;
grant execute on function priv.salvar_parametros_preco(uuid, uuid, numeric, numeric, numeric, int, text, numeric, numeric, boolean, text, numeric, text),
  priv.salvar_cenario_preco(uuid, uuid, text, numeric, text, numeric, text), priv.aprovar_cenario_minimo(uuid, uuid, numeric, text, uuid),
  priv.aprovar_preco(uuid, uuid, text, uuid, numeric), priv.remover_cenario_preco(uuid, uuid), priv.pode_ver_piso(uuid), priv.piso_autorizado(uuid, uuid) to vv_api;

-- migrate:down
-- Restaura as funções das migrations 20261111100000 e 20261123100000.
drop function priv.piso_autorizado(uuid, uuid), priv.pode_ver_piso(uuid), priv.remover_cenario_preco(uuid, uuid), priv.aprovar_cenario_minimo(uuid, uuid, numeric, text, uuid),
  priv.salvar_cenario_preco(uuid, uuid, text, numeric, text, numeric, text),
  priv.salvar_parametros_preco(uuid, uuid, numeric, numeric, numeric, int, text, numeric, numeric, boolean, text, numeric, text);
create function priv.salvar_parametros_preco(
  p_empresa uuid, p_id uuid, p_quantidade numeric, p_margem_desejada numeric, p_margem_minima numeric, p_casas int, p_arredondamento text,
  p_preco_proposto numeric, p_limite_inexequivel numeric, p_me_epp boolean, p_modalidade text
) returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  update priv.precificacoes
     set quantidade = p_quantidade, margem_desejada_pct = p_margem_desejada, margem_minima_pct = p_margem_minima, casas_unitario = p_casas,
         arredondamento = p_arredondamento, preco_proposto_unit = p_preco_proposto, limite_inexequivel_pct = p_limite_inexequivel,
         me_epp = coalesce(p_me_epp, false), modalidade_empate = p_modalidade,
         aprovado_por = null, aprovado_em = null, justificativa_abaixo = null
   where id = p_id and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  perform priv.recalcular_preco(p_empresa, p_id);
end;
$$;
grant execute on function priv.salvar_parametros_preco(uuid, uuid, numeric, numeric, numeric, int, text, numeric, numeric, boolean, text) to vv_api;
create or replace function priv.adicionar_linha_preco(p_empresa uuid, p_id uuid, p_nome text, p_tipo text, p_categoria text, p_forma text, p_valor numeric, p_percentual numeric)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_linha uuid;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from priv.precificacoes where id = p_id and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  insert into priv.preco_linhas (empresa_id, precificacao_id, nome, tipo, categoria, forma, valor, percentual)
  values (p_empresa, p_id, btrim(p_nome), p_tipo, p_categoria, p_forma, p_valor, p_percentual) returning id into v_linha;
  update priv.precificacoes set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null where id = p_id;
  perform priv.recalcular_preco(p_empresa, p_id);
  return v_linha;
end;
$$;

create or replace function priv.remover_linha_preco(p_empresa uuid, p_linha uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_prec uuid;
begin
  if not core.has_permission(p_empresa, 'precos', 'editar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  update priv.preco_linhas set deleted_at = now() where id = p_linha and empresa_id = p_empresa and deleted_at is null returning precificacao_id into v_prec;
  if not found then
    raise exception 'linha não encontrada' using errcode = 'no_data_found';
  end if;
  update priv.precificacoes set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null where id = v_prec;
  perform priv.recalcular_preco(p_empresa, v_prec);
end;
$$;

drop function priv.aprovar_preco(uuid, uuid, text, uuid, numeric);
create function priv.aprovar_preco(p_empresa uuid, p_id uuid, p_justificativa text, p_step_up uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v record;
begin
  if not core.has_permission(p_empresa, 'precos', 'aprovar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select calculado_em, erro_calculo, abaixo_do_minimo into v from priv.precificacoes where id = p_id and empresa_id = p_empresa and deleted_at is null;
  if not found then
    raise exception 'precificação não encontrada' using errcode = 'no_data_found';
  end if;
  if v.calculado_em is null or v.erro_calculo is not null then
    raise exception 'só se aprova um preço calculado sem erro' using errcode = 'invalid_parameter_value';
  end if;
  if v.abaixo_do_minimo and char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
    raise exception 'preço abaixo do mínimo exige justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  if v.abaixo_do_minimo then
    perform core.exigir_step_up(p_step_up, 'preco_abaixo_minimo', p_empresa, 'preco:' || p_id);
  end if;
  update priv.precificacoes
     set aprovado_por = core.usuario_atual(), aprovado_em = now(), justificativa_abaixo = case when v.abaixo_do_minimo then btrim(p_justificativa) end
   where id = p_id;
end;
$$;

revoke all on function priv.aprovar_preco(uuid, uuid, text, uuid) from public;
grant execute on function priv.aprovar_preco(uuid, uuid, text, uuid) to vv_api;

drop function priv.tem_proposta_final(uuid), priv.invalidar_preco(uuid, uuid), priv.preco_do_resultado(numeric, text, numeric);
drop table priv.cenarios_preco;
alter table priv.precificacoes drop column cenarios_fora_de_ordem, drop column hash_insumos, drop column base_disputa, drop column percentual_empate_pct;
