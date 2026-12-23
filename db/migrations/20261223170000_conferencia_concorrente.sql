-- Fase 10 (10.4) · Conferência da habilitação da concorrente contra as exigências do edital (serviço único 3.5) e números declarados por ela
-- (índices, quantidades de atestado). A pessoa informa o que viu nos documentos; quem compara é o worker (rules/concorrente.py). O sistema não
-- classifica a falha nem recomenda recorrer.

-- migrate:up
create table priv.parecer_conferencias (
  id             uuid primary key default core.uuid_v7(),
  empresa_id     uuid not null references core.empresas (id) on delete cascade,
  parecer_id     uuid not null,
  -- documento: uma linha por exigência do edital
  exigencia_id   uuid,
  apresentado    boolean,
  validade       date,
  sem_vencimento boolean,
  -- número: apurado = numerador / denominador, comparado com o limite do edital (mínimo, ou máximo em índice como o de endividamento)
  rotulo         text check (char_length(rotulo) between 3 and 200),
  numerador      numeric(18, 4),  -- pode ser negativo (patrimônio líquido)
  denominador    numeric(18, 4) check (denominador >= 0),
  sentido        text check (sentido in ('minimo', 'maximo')),
  limite         numeric(18, 4) check (limite >= 0),
  prova          text check (char_length(prova) <= 1000),
  -- resultado do worker; nulo = ainda não conferido
  situacao       text check (situacao in ('valido', 'vencido', 'ausente', 'depende_conferencia', 'atende', 'nao_atende')),
  apurado        numeric,
  sessao         date,
  aviso          text check (char_length(aviso) <= 500),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid default core.usuario_atual(),
  foreign key (parecer_id, empresa_id) references priv.pareceres_recursais (id, empresa_id) on delete cascade,
  foreign key (exigencia_id, empresa_id) references priv.checklist_exigencias (id, empresa_id) on delete cascade,
  check (case when exigencia_id is not null
              then apresentado is not null and sem_vencimento is not null and num_nonnulls(rotulo, numerador, denominador, sentido, limite) = 0
                   and (validade is null or (apresentado and not sem_vencimento))
              else num_nonnulls(rotulo, numerador, denominador, sentido, limite) = 5 and num_nonnulls(apresentado, validade, sem_vencimento) = 0 end),
  unique (parecer_id, exigencia_id)
);
create index parecer_conferencias_empresa_idx on priv.parecer_conferencias (empresa_id);
create index parecer_conferencias_exigencia_idx on priv.parecer_conferencias (exigencia_id) where exigencia_id is not null;
create trigger parecer_conferencias_updated_at before update on priv.parecer_conferencias for each row execute function core.set_updated_at();
create trigger parecer_conferencias_audit after insert or update or delete on priv.parecer_conferencias for each row execute function audit.registrar();
alter table priv.parecer_conferencias enable always trigger parecer_conferencias_audit;

alter table priv.parecer_conferencias enable row level security;
create policy parecer_conferencias_select on priv.parecer_conferencias for select to vv_api using (core.has_permission(empresa_id, 'juridico', 'visualizar'));
grant select on priv.parecer_conferencias to vv_api, vv_worker;
grant update (situacao, apurado, sessao, aviso) on priv.parecer_conferencias to vv_worker;

-- Interna: confere permissão e parecer, trava o parecer e devolve o acompanhamento dele.
create function priv.parecer_para_conferir(p_empresa uuid, p_parecer uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_acomp uuid;
begin
  if core.has_permission(p_empresa, 'juridico', 'elaborar_peca') then
    select pa.acompanhamento_id into v_acomp
      from priv.pareceres_recursais r join priv.participacoes pa on pa.id = r.participacao_id and pa.empresa_id = r.empresa_id
     where r.id = p_parecer and r.empresa_id = p_empresa for update of r;
  end if;
  if v_acomp is null then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  return v_acomp;
end;
$$;

create function priv.conferir_exigencia_concorrente(p_empresa uuid, p_parecer uuid, p_exigencia uuid, p_apresentado boolean, p_validade date, p_sem_vencimento boolean, p_prova text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_acomp uuid := priv.parecer_para_conferir(p_empresa, p_parecer);
  v_id uuid;
begin
  if not exists (select 1 from priv.checklist_exigencias where id = p_exigencia and empresa_id = p_empresa and acompanhamento_id = v_acomp and aplicavel and deleted_at is null) then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  insert into priv.parecer_conferencias (empresa_id, parecer_id, exigencia_id, apresentado, validade, sem_vencimento, prova)
  values (p_empresa, p_parecer, p_exigencia, p_apresentado, p_validade, p_sem_vencimento, nullif(btrim(p_prova), ''))
  on conflict (parecer_id, exigencia_id) do update set apresentado = excluded.apresentado, validade = excluded.validade, sem_vencimento = excluded.sem_vencimento,
         prova = excluded.prova, situacao = null, apurado = null, sessao = null, aviso = null
  returning id into v_id;
  perform priv.enfileirar_parecer(p_empresa, p_parecer);
  return v_id;
end;
$$;

-- Cria (p_id nulo) ou altera uma comparação numérica.
create function priv.conferir_numero_concorrente(p_empresa uuid, p_parecer uuid, p_id uuid, p_rotulo text, p_numerador numeric, p_denominador numeric, p_sentido text, p_limite numeric, p_prova text)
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

create function priv.remover_conferencia_concorrente(p_empresa uuid, p_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if core.has_permission(p_empresa, 'juridico', 'elaborar_peca') then
    delete from priv.parecer_conferencias where id = p_id and empresa_id = p_empresa;
    if found then
      return;
    end if;
  end if;
  raise exception 'não encontrado' using errcode = 'no_data_found';
end;
$$;

-- As exigências do edital e o que já se conferiu da concorrente. Quem vê o parecer pode não ter acesso ao módulo de documentos: daqui só sai o nome da
-- exigência, nunca documento da empresa.
create function priv.exigencias_do_parecer(p_empresa uuid, p_parecer uuid)
returns table (exigencia_id uuid, nome text, pasta text)
language sql
stable
security definer
set search_path = ''
as $$
  select e.id, t.nome, t.pasta
    from priv.pareceres_recursais r
    join priv.participacoes pa on pa.id = r.participacao_id and pa.empresa_id = r.empresa_id
    join priv.checklist_exigencias e on e.acompanhamento_id = pa.acompanhamento_id and e.empresa_id = r.empresa_id and e.aplicavel and e.deleted_at is null
    join pub.tipos_documento t on t.id = e.tipo_id
   where r.id = p_parecer and r.empresa_id = p_empresa and core.has_permission(p_empresa, 'juridico', 'visualizar')
   order by t.nome, e.id
$$;

-- Mudou a data da sessão ou a exigência: a situação gravada pode ter ficado velha, e o worker refaz.
create function priv.parecer_apos_checklist()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_acomp uuid := case when tg_table_name = 'acompanhamentos' then (to_jsonb(new) ->> 'id')::uuid else (to_jsonb(new) ->> 'acompanhamento_id')::uuid end;
begin
  perform priv.enfileirar_parecer(r.empresa_id, r.id)
     from priv.pareceres_recursais r join priv.participacoes pa on pa.id = r.participacao_id and pa.empresa_id = r.empresa_id
    where pa.acompanhamento_id = v_acomp and r.empresa_id = new.empresa_id and exists (select 1 from priv.parecer_conferencias c where c.parecer_id = r.id);
  return null;
end;
$$;
create trigger acompanhamentos_parecer after update of data_abertura, abertura_confirmada, abertura_reconfirmar on priv.acompanhamentos
  for each row when ((old.data_abertura, old.abertura_confirmada, old.abertura_reconfirmar) is distinct from (new.data_abertura, new.abertura_confirmada, new.abertura_reconfirmar)) execute function priv.parecer_apos_checklist();
create trigger checklist_exigencias_parecer after update of conferencia_manual, regularidade_fiscal on priv.checklist_exigencias
  for each row when (old.conferencia_manual is distinct from new.conferencia_manual or old.regularidade_fiscal is distinct from new.regularidade_fiscal)
  execute function priv.parecer_apos_checklist();

-- Outra concorrente no mesmo parecer: o que se conferiu era da anterior.
create function priv.parecer_trocou_concorrente()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from priv.parecer_conferencias where parecer_id = new.id;
  return null;
end;
$$;
create trigger pareceres_trocou_concorrente after update of concorrente on priv.pareceres_recursais
  for each row when (old.concorrente is distinct from new.concorrente) execute function priv.parecer_trocou_concorrente();

revoke all on function priv.parecer_trocou_concorrente(), priv.parecer_apos_checklist(), priv.parecer_para_conferir(uuid, uuid), priv.conferir_exigencia_concorrente(uuid, uuid, uuid, boolean, date, boolean, text),
  priv.conferir_numero_concorrente(uuid, uuid, uuid, text, numeric, numeric, text, numeric, text), priv.remover_conferencia_concorrente(uuid, uuid), priv.exigencias_do_parecer(uuid, uuid) from public;
grant execute on function priv.conferir_exigencia_concorrente(uuid, uuid, uuid, boolean, date, boolean, text),
  priv.conferir_numero_concorrente(uuid, uuid, uuid, text, numeric, numeric, text, numeric, text), priv.remover_conferencia_concorrente(uuid, uuid), priv.exigencias_do_parecer(uuid, uuid) to vv_api;

-- migrate:down
drop trigger pareceres_trocou_concorrente on priv.pareceres_recursais;
drop function priv.parecer_trocou_concorrente();
drop trigger checklist_exigencias_parecer on priv.checklist_exigencias;
drop trigger acompanhamentos_parecer on priv.acompanhamentos;
drop function priv.parecer_apos_checklist();
drop function priv.exigencias_do_parecer(uuid, uuid), priv.remover_conferencia_concorrente(uuid, uuid),
  priv.conferir_numero_concorrente(uuid, uuid, uuid, text, numeric, numeric, text, numeric, text), priv.conferir_exigencia_concorrente(uuid, uuid, uuid, boolean, date, boolean, text),
  priv.parecer_para_conferir(uuid, uuid);
drop table priv.parecer_conferencias;
