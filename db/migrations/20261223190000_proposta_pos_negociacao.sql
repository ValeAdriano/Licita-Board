-- Fase 07 §9.11 (5b) e Fase 08 (8.2) · Q-66: a proposta final sai com o preço após a negociação, aprovado com a mesma alçada do mínimo autorizado
-- (abaixo do preço mínimo ou do piso aprovado: justificativa e reautenticação). Entram só os itens negociados.

-- migrate:up
alter table priv.cenarios_preco drop constraint cenarios_preco_check1;
alter table priv.cenarios_preco add constraint cenarios_preco_check1 check (aprovado_em is null or tipo in ('minimo_autorizado', 'pos_negociacao'));

-- O nome fica (a rota e os grants já o usam); passa a aprovar também o preço após a negociação.
create or replace function priv.aprovar_cenario_minimo(p_empresa uuid, p_cenario uuid, p_preco_unit numeric, p_justificativa text, p_step_up uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  c record;
  v_hash text;
  v_abaixo boolean;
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
  if c.tipo not in ('minimo_autorizado', 'pos_negociacao') then
    raise exception 'só o mínimo autorizado e o preço após a negociação são aprovados' using errcode = 'invalid_parameter_value';
  end if;
  if c.calculado_em is null or c.erro_calculo is not null or c.hash_insumos is distinct from v_hash then
    raise exception 'só se aprova um cenário calculado, sem erro e com os custos atuais' using errcode = 'invalid_parameter_value';
  end if;
  if p_preco_unit is distinct from c.preco_unit then  -- aprova o número que viu, não o que outro usuário acabou de salvar
    raise exception 'o preço mudou desde que você abriu a tela: confira e aprove de novo' using errcode = 'invalid_parameter_value';
  end if;
  v_abaixo := coalesce(c.abaixo_do_minimo, false) or coalesce(c.abaixo_do_autorizado, false);  -- fechar abaixo do piso já aprovado também pede alçada
  if v_abaixo then
    if char_length(btrim(coalesce(p_justificativa, ''))) < 10 then
      raise exception 'preço abaixo do mínimo exige justificativa (mínimo 10 caracteres)' using errcode = 'invalid_parameter_value';
    end if;
    perform core.exigir_step_up(p_step_up, 'preco_abaixo_minimo', p_empresa, 'cenario:' || p_cenario);
  end if;
  update priv.cenarios_preco
     set aprovado_por = core.usuario_atual(), aprovado_em = now(), aprovacao_derrubada = false,
         justificativa_abaixo = case when v_abaixo then btrim(p_justificativa) end
   where id = p_cenario;
  if c.tipo <> 'minimo_autorizado' then
    return;  -- só o piso muda a comparação dos outros
  end if;
  -- preço negociado aprovado antes, abaixo do novo piso: a alçada precisa ser pedida de novo
  update priv.cenarios_preco set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null, aprovacao_derrubada = true
   where precificacao_id = c.precificacao_id and tipo = 'pos_negociacao' and deleted_at is null and aprovado_em is not null and preco_unit < c.preco_unit;
  -- os outros cenários passam a comparar com o novo piso: até lá, sem número (o do piso fica, senão ele sumiria para quem opera a sessão)
  update priv.cenarios_preco set calculado_em = null where precificacao_id = c.precificacao_id and tipo <> 'minimo_autorizado' and deleted_at is null;
  perform priv.recalcular_preco(p_empresa, c.precificacao_id);
end;
$$;

create or replace function priv.criar_proposta(p_empresa uuid, p_acomp uuid, p_representante uuid, p_tipo text, p_validade int, p_prazo int, p_garantia int, p_condicoes text, p_local text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_itens jsonb;
  v_total numeric(18, 4);
begin
  if not core.has_permission(p_empresa, 'propostas', 'cadastrar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from priv.acompanhamentos where id = p_acomp and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'acompanhamento não encontrado' using errcode = 'no_data_found';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'participacao_id', pa.id, 'numero_item', i.numero_item, 'descricao', i.descricao, 'unidade', i.unidade_medida,
           'quantidade', pr.quantidade::text, 'valor_unitario', coalesce(c.preco_unit, pr.preco_final_unit)::text, 'valor_total', coalesce(c.total, pr.total_proposta)::text,
           'produto_id', pr.produto_id, 'marca', coalesce(p.marca, pa.marca), 'modelo', coalesce(p.modelo, pa.modelo), 'casas', pr.casas_unitario) order by i.numero_item), '[]'::jsonb),
         coalesce(sum(coalesce(c.total, pr.total_proposta)), 0)
    into v_itens, v_total
    from priv.participacoes pa
    join priv.precificacoes pr on pr.participacao_id = pa.id and pr.empresa_id = pa.empresa_id and pr.deleted_at is null and pr.erro_calculo is null
    -- proposta final (8.2): só os itens com preço após a negociação aprovado, e por esse preço
    left join priv.cenarios_preco c on p_tipo = 'final' and c.precificacao_id = pr.id and c.empresa_id = pr.empresa_id and c.tipo = 'pos_negociacao'
      and c.deleted_at is null and c.aprovado_em is not null and c.erro_calculo is null
    left join pub.edital_itens i on i.id = pa.item_id
    left join priv.produtos p on p.id = pr.produto_id
   where pa.acompanhamento_id = p_acomp and pa.empresa_id = p_empresa and pa.deleted_at is null
     and case when p_tipo = 'final' then c.id is not null else pr.aprovado_em is not null end
     -- vale a precificação que a tela mostra (a mais antiga): outra criada em paralelo repetiria o item
     and pr.id = (select x.id from priv.precificacoes x where x.participacao_id = pa.id and x.empresa_id = pa.empresa_id and x.deleted_at is null order by x.created_at limit 1);
  if jsonb_array_length(v_itens) = 0 then
    raise exception '%', case when p_tipo = 'final' then 'nenhum item com preço após a negociação aprovado (informe e aprove na formação de preços)'
                              else 'nenhum item com preço aprovado (aprove o preço na formação de preços)' end using errcode = 'invalid_parameter_value';
  end if;
  insert into priv.propostas (empresa_id, acompanhamento_id, versao, tipo, representante_id, validade_dias, prazo_entrega_dias, garantia_meses, condicoes, local_assinatura, conteudo, total)
  values (p_empresa, p_acomp, coalesce((select max(versao) from priv.propostas where acompanhamento_id = p_acomp), 0) + 1, p_tipo, p_representante, p_validade, p_prazo, p_garantia,
          nullif(btrim(p_condicoes), ''), nullif(btrim(p_local), ''), v_itens, v_total)
  returning id into v_id;
  perform priv.enfileirar_proposta(p_empresa, v_id);
  return v_id;
end;
$$;

-- migrate:down
update priv.cenarios_preco set aprovado_por = null, aprovado_em = null, justificativa_abaixo = null where tipo = 'pos_negociacao' and aprovado_em is not null;
alter table priv.cenarios_preco drop constraint cenarios_preco_check1;
alter table priv.cenarios_preco add constraint cenarios_preco_check1 check (aprovado_em is null or tipo = 'minimo_autorizado');

create or replace function priv.aprovar_cenario_minimo(p_empresa uuid, p_cenario uuid, p_preco_unit numeric, p_justificativa text, p_step_up uuid)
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

create or replace function priv.criar_proposta(p_empresa uuid, p_acomp uuid, p_representante uuid, p_tipo text, p_validade int, p_prazo int, p_garantia int, p_condicoes text, p_local text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_itens jsonb;
  v_total numeric(18, 4);
begin
  if not core.has_permission(p_empresa, 'propostas', 'cadastrar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from priv.acompanhamentos where id = p_acomp and empresa_id = p_empresa and deleted_at is null) then
    raise exception 'acompanhamento não encontrado' using errcode = 'no_data_found';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'participacao_id', pa.id, 'numero_item', i.numero_item, 'descricao', i.descricao, 'unidade', i.unidade_medida,
           'quantidade', pr.quantidade::text, 'valor_unitario', pr.preco_final_unit::text, 'valor_total', pr.total_proposta::text,
           'produto_id', pr.produto_id, 'marca', coalesce(p.marca, pa.marca), 'modelo', coalesce(p.modelo, pa.modelo), 'casas', pr.casas_unitario) order by i.numero_item), '[]'::jsonb),
         coalesce(sum(pr.total_proposta), 0)
    into v_itens, v_total
    from priv.participacoes pa
    join priv.precificacoes pr on pr.participacao_id = pa.id and pr.empresa_id = pa.empresa_id and pr.deleted_at is null and pr.aprovado_em is not null and pr.erro_calculo is null
    left join pub.edital_itens i on i.id = pa.item_id
    left join priv.produtos p on p.id = pr.produto_id
   where pa.acompanhamento_id = p_acomp and pa.empresa_id = p_empresa and pa.deleted_at is null;
  if jsonb_array_length(v_itens) = 0 then
    raise exception 'nenhum item com preço aprovado (aprove o preço na formação de preços)' using errcode = 'invalid_parameter_value';
  end if;
  insert into priv.propostas (empresa_id, acompanhamento_id, versao, tipo, representante_id, validade_dias, prazo_entrega_dias, garantia_meses, condicoes, local_assinatura, conteudo, total)
  values (p_empresa, p_acomp, coalesce((select max(versao) from priv.propostas where acompanhamento_id = p_acomp), 0) + 1, p_tipo, p_representante, p_validade, p_prazo, p_garantia,
          nullif(btrim(p_condicoes), ''), nullif(btrim(p_local), ''), v_itens, v_total)
  returning id into v_id;
  perform priv.enfileirar_proposta(p_empresa, v_id);
  return v_id;
end;
$$;
