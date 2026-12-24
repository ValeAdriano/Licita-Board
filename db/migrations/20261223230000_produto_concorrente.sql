-- Q-70 (10.4): matriz técnica do produto da concorrente. A pessoa informa o que está na proposta ou na ficha dela para cada requisito que a análise
-- técnica já tem; o worker compara com as mesmas regras do nosso produto (rules/comparacao.py). Mais um tipo de linha em priv.parecer_conferencias.

-- migrate:up
alter table priv.parecer_conferencias
  add column requisito_id    uuid,
  add column oferta_numero   numeric(30, 12),
  add column oferta_texto    text check (char_length(oferta_texto) between 1 and 500),
  add column oferta_booleano boolean,
  add column unidade_id      uuid references pub.unidades (id),
  add foreign key (requisito_id, empresa_id) references priv.requisitos_item (id, empresa_id) on delete cascade,
  add unique (parecer_id, requisito_id),
  drop constraint parecer_conferencias_check,
  add constraint parecer_conferencias_check check (
    case when requisito_id is not null
         then num_nonnulls(oferta_numero, oferta_texto, oferta_booleano) = 1 and (unidade_id is null or oferta_numero is not null) and prova is not null
              and num_nonnulls(exigencia_id, apresentado, validade, sem_vencimento, rotulo, numerador, denominador, sentido, limite) = 0
         when exigencia_id is not null
         then apresentado is not null and sem_vencimento is not null and (validade is null or (apresentado and not sem_vencimento))
              and num_nonnulls(rotulo, numerador, denominador, sentido, limite, oferta_numero, oferta_texto, oferta_booleano, unidade_id) = 0
         else num_nonnulls(rotulo, numerador, denominador, sentido, limite) = 5
              and num_nonnulls(apresentado, validade, sem_vencimento, oferta_numero, oferta_texto, oferta_booleano, unidade_id) = 0 end);
create index parecer_conferencias_requisito_idx on priv.parecer_conferencias (requisito_id) where requisito_id is not null;

-- A de 20261223170000, sem contar nem alterar as linhas de requisito.
create or replace function priv.conferir_numero_concorrente(p_empresa uuid, p_parecer uuid, p_id uuid, p_rotulo text, p_numerador numeric, p_denominador numeric, p_sentido text, p_limite numeric, p_prova text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid := p_id;
begin
  perform priv.parecer_para_conferir(p_empresa, p_parecer);
  if v_id is null then
    if (select count(*) from priv.parecer_conferencias where parecer_id = p_parecer and rotulo is not null) >= 50 then
      raise exception 'limite de 50 comparações por parecer' using errcode = 'invalid_parameter_value';
    end if;
    insert into priv.parecer_conferencias (empresa_id, parecer_id, rotulo, numerador, denominador, sentido, limite, prova)
    values (p_empresa, p_parecer, btrim(p_rotulo), p_numerador, p_denominador, p_sentido, p_limite, nullif(btrim(p_prova), ''))
    returning id into v_id;
  else
    update priv.parecer_conferencias set rotulo = btrim(p_rotulo), numerador = p_numerador, denominador = p_denominador, sentido = p_sentido, limite = p_limite, prova = nullif(btrim(p_prova), ''),
           situacao = null, apurado = null, sessao = null, aviso = null
     where id = v_id and parecer_id = p_parecer and empresa_id = p_empresa and rotulo is not null;
    if not found then
      raise exception 'não encontrado' using errcode = 'no_data_found';
    end if;
  end if;
  perform priv.enfileirar_parecer(p_empresa, p_parecer);
  return v_id;
end;
$$;

-- Requisitos que valem para o item do parecer: os que uma pessoa cadastrou ou confirmou, com citação do edital. Quem vê o parecer pode não ter o módulo de análises.
create function priv.requisitos_do_parecer(p_empresa uuid, p_parecer uuid)
returns setof priv.requisitos_item
language sql
stable
security definer
set search_path = ''
as $$
  select q.*
    from priv.pareceres_recursais r join priv.requisitos_item q on q.participacao_id = r.participacao_id and q.empresa_id = r.empresa_id
   where r.id = p_parecer and r.empresa_id = p_empresa and core.has_permission(p_empresa, 'juridico', 'visualizar')
     and q.deleted_at is null and q.citacao_edital is not null and (q.origem <> 'ia' or q.confirmado_em is not null)
   order by q.created_at, q.id
$$;

create function priv.conferir_produto_concorrente(p_empresa uuid, p_parecer uuid, p_requisito uuid, p_numero numeric, p_texto text, p_booleano boolean, p_unidade uuid, p_prova text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  perform priv.parecer_para_conferir(p_empresa, p_parecer);
  if not exists (select 1 from priv.requisitos_do_parecer(p_empresa, p_parecer) q where q.id = p_requisito) then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  insert into priv.parecer_conferencias (empresa_id, parecer_id, requisito_id, oferta_numero, oferta_texto, oferta_booleano, unidade_id, prova)
  values (p_empresa, p_parecer, p_requisito, p_numero, nullif(btrim(p_texto), ''), p_booleano, p_unidade, nullif(btrim(p_prova), ''))
  on conflict (parecer_id, requisito_id) do update set oferta_numero = excluded.oferta_numero, oferta_texto = excluded.oferta_texto, oferta_booleano = excluded.oferta_booleano,
         unidade_id = excluded.unidade_id, prova = excluded.prova, situacao = null, apurado = null, sessao = null, aviso = null
  returning id into v_id;
  perform priv.enfileirar_parecer(p_empresa, p_parecer);
  return v_id;
end;
$$;
revoke all on function priv.requisitos_do_parecer(uuid, uuid), priv.conferir_produto_concorrente(uuid, uuid, uuid, numeric, text, boolean, uuid, text) from public;
grant execute on function priv.requisitos_do_parecer(uuid, uuid), priv.conferir_produto_concorrente(uuid, uuid, uuid, numeric, text, boolean, uuid, text) to vv_api;

-- migrate:down
drop function priv.conferir_produto_concorrente(uuid, uuid, uuid, numeric, text, boolean, uuid, text), priv.requisitos_do_parecer(uuid, uuid);
delete from priv.parecer_conferencias where requisito_id is not null;  -- a versão anterior não tem este tipo de linha
create or replace function priv.conferir_numero_concorrente(p_empresa uuid, p_parecer uuid, p_id uuid, p_rotulo text, p_numerador numeric, p_denominador numeric, p_sentido text, p_limite numeric, p_prova text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid := p_id;
begin
  perform priv.parecer_para_conferir(p_empresa, p_parecer);
  if v_id is null then
    if (select count(*) from priv.parecer_conferencias where parecer_id = p_parecer and exigencia_id is null) >= 50 then
      raise exception 'limite de 50 comparações por parecer' using errcode = 'invalid_parameter_value';
    end if;
    insert into priv.parecer_conferencias (empresa_id, parecer_id, rotulo, numerador, denominador, sentido, limite, prova)
    values (p_empresa, p_parecer, btrim(p_rotulo), p_numerador, p_denominador, p_sentido, p_limite, nullif(btrim(p_prova), ''))
    returning id into v_id;
  else
    update priv.parecer_conferencias set rotulo = btrim(p_rotulo), numerador = p_numerador, denominador = p_denominador, sentido = p_sentido, limite = p_limite, prova = nullif(btrim(p_prova), ''),
           situacao = null, apurado = null, sessao = null, aviso = null
     where id = v_id and parecer_id = p_parecer and empresa_id = p_empresa and exigencia_id is null;
    if not found then
      raise exception 'não encontrado' using errcode = 'no_data_found';
    end if;
  end if;
  perform priv.enfileirar_parecer(p_empresa, p_parecer);
  return v_id;
end;
$$;
alter table priv.parecer_conferencias
  drop constraint parecer_conferencias_check,
  drop column requisito_id, drop column oferta_numero, drop column oferta_texto, drop column oferta_booleano, drop column unidade_id,
  add constraint parecer_conferencias_check check (case when exigencia_id is not null
              then apresentado is not null and sem_vencimento is not null and num_nonnulls(rotulo, numerador, denominador, sentido, limite) = 0
                   and (validade is null or (apresentado and not sem_vencimento))
              else num_nonnulls(rotulo, numerador, denominador, sentido, limite) = 5 and num_nonnulls(apresentado, validade, sem_vencimento) = 0 end);
