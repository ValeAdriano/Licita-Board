-- Fase 05 · RF-05.13: a planilha pode trazer a modalidade em coluna própria. Sem ela, "Dispensa | 12/2026" casava com o Pregão 12/2026.
-- Igual à função da migration 20261223100000, com o campo 'modalidade' na lista aceita.

-- migrate:up
create or replace function priv.mapear_importacao_agenda(p_empresa uuid, p_importacao uuid, p_mapeamento jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_imp record;
  v_colunas int;
begin
  if not core.has_permission(p_empresa, 'agenda', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select id, status, colunas into v_imp from priv.importacoes_agenda
   where id = p_importacao and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'importação não encontrada' using errcode = 'no_data_found';
  end if;
  if v_imp.status not in ('lida', 'calculando', 'previa') then  -- 'calculando': refazer se o job morreu; o job antigo não acha mais nada a fazer
    raise exception 'esta importação não aceita mapeamento agora' using errcode = 'invalid_parameter_value';
  end if;
  v_colunas := jsonb_array_length(v_imp.colunas);
  if p_mapeamento is null or jsonb_typeof(p_mapeamento) <> 'object' then
    raise exception 'mapeamento inválido' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
    select 1 from jsonb_each(p_mapeamento) m
     where m.key not in ('link_pncp', 'link_disputa', 'cnpj_empresa', 'cnpj_orgao', 'numero_edital', 'processo', 'item', 'orgao',
                         'abertura', 'portal', 'marca', 'modelo', 'valor_unitario', 'observacoes', 'modalidade')
        or jsonb_typeof(m.value) <> 'number' or m.value::text !~ '^[0-9]{1,3}$' or m.value::text::int >= v_colunas) then
    raise exception 'mapeamento com campo ou coluna inválida' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) <> count(distinct m.value) from jsonb_each(p_mapeamento) m) then
    raise exception 'a mesma coluna foi usada em dois campos' using errcode = 'invalid_parameter_value';
  end if;
  if not (p_mapeamento ? 'link_pncp' or ((p_mapeamento ? 'numero_edital' or p_mapeamento ? 'processo')
                                         and (p_mapeamento ? 'orgao' or p_mapeamento ? 'cnpj_orgao'))) then
    raise exception 'informe a coluna do link do PNCP, ou a do número do edital (ou processo) junto com a do órgão' using errcode = 'invalid_parameter_value';
  end if;
  update priv.importacoes_agenda set mapeamento = p_mapeamento, status = 'calculando', erro = null where id = p_importacao;
  perform ops.enfileirar('previa_importacao_agenda', p_empresa, jsonb_build_object('importacao_id', p_importacao),
                         'planilha_previa:' || p_importacao || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'));
end;
$$;

-- migrate:down
create or replace function priv.mapear_importacao_agenda(p_empresa uuid, p_importacao uuid, p_mapeamento jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_imp record;
  v_colunas int;
begin
  if not core.has_permission(p_empresa, 'agenda', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select id, status, colunas into v_imp from priv.importacoes_agenda
   where id = p_importacao and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'importação não encontrada' using errcode = 'no_data_found';
  end if;
  if v_imp.status not in ('lida', 'calculando', 'previa') then  -- 'calculando': refazer se o job morreu; o job antigo não acha mais nada a fazer
    raise exception 'esta importação não aceita mapeamento agora' using errcode = 'invalid_parameter_value';
  end if;
  v_colunas := jsonb_array_length(v_imp.colunas);
  if p_mapeamento is null or jsonb_typeof(p_mapeamento) <> 'object' then
    raise exception 'mapeamento inválido' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
    select 1 from jsonb_each(p_mapeamento) m
     where m.key not in ('link_pncp', 'link_disputa', 'cnpj_empresa', 'cnpj_orgao', 'numero_edital', 'processo', 'item', 'orgao',
                         'abertura', 'portal', 'marca', 'modelo', 'valor_unitario', 'observacoes')
        or jsonb_typeof(m.value) <> 'number' or m.value::text !~ '^[0-9]{1,3}$' or m.value::text::int >= v_colunas) then
    raise exception 'mapeamento com campo ou coluna inválida' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) <> count(distinct m.value) from jsonb_each(p_mapeamento) m) then
    raise exception 'a mesma coluna foi usada em dois campos' using errcode = 'invalid_parameter_value';
  end if;
  if not (p_mapeamento ? 'link_pncp' or ((p_mapeamento ? 'numero_edital' or p_mapeamento ? 'processo')
                                         and (p_mapeamento ? 'orgao' or p_mapeamento ? 'cnpj_orgao'))) then
    raise exception 'informe a coluna do link do PNCP, ou a do número do edital (ou processo) junto com a do órgão' using errcode = 'invalid_parameter_value';
  end if;
  update priv.importacoes_agenda set mapeamento = p_mapeamento, status = 'calculando', erro = null where id = p_importacao;
  perform ops.enfileirar('previa_importacao_agenda', p_empresa, jsonb_build_object('importacao_id', p_importacao),
                         'planilha_previa:' || p_importacao || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'));
end;
$$;
