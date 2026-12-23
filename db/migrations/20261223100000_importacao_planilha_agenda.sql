-- Fase 05 · RF-05.13 (spec 05 §4 regra 11): importar a planilha da agenda. O arquivo entra pelo upload seguro da Fase 03 (tipo `agenda_planilha`);
-- o worker lê só valores e sugere o mapeamento; a pessoa confirma o mapeamento e vê a prévia; só a confirmação grava na agenda.
-- A linha só se liga a edital que já existe em `pub` (visível a todas as empresas): criar edital a partir da planilha mostraria a agenda da
-- empresa às outras. Linha sem edital fica INCONSISTENTE com o motivo. Nada já existente na agenda é alterado.
-- As linhas guardam a planilha inteira, inclusive colunas não usadas (podem ter custo ou margem): só quem importa (agenda/cadastrar) as lê.

-- migrate:up
insert into pub.tipos_documento (slug, nome, pasta, exige_validade, emissor_url, ordem)
values ('agenda_planilha', 'Planilha da agenda (importação)', 'licitacao', false, null, 396)
on conflict (slug) do nothing;

create table priv.importacoes_agenda (
  id             uuid primary key default core.uuid_v7(),
  empresa_id     uuid not null references core.empresas (id) on delete cascade,
  documento_id   uuid not null,
  versao_id      uuid not null references priv.documento_versoes (id) on delete cascade,
  status         text not null default 'enviada' check (status in ('enviada', 'lida', 'calculando', 'previa', 'confirmada', 'falhou')),
  erro           text check (char_length(erro) <= 300),
  aba            text check (char_length(aba) <= 100),
  abas_ignoradas text[] not null default '{}',
  colunas        jsonb not null default '[]' check (jsonb_typeof(colunas) = 'array'),
  mapeamento     jsonb not null default '{}' check (jsonb_typeof(mapeamento) = 'object'),  -- campo -> índice da coluna
  resumo         jsonb not null default '{}' check (jsonb_typeof(resumo) = 'object'),      -- contagem por resultado
  confirmada_por uuid references core.usuarios (id),
  confirmada_em  timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid default core.usuario_atual(),
  deleted_at     timestamptz,
  foreign key (documento_id, empresa_id) references priv.documentos (id, empresa_id) on delete cascade,
  unique (id, empresa_id),
  check ((status = 'confirmada') = (confirmada_em is not null) and (confirmada_por is null) = (confirmada_em is null))
);
create index importacoes_agenda_empresa_idx on priv.importacoes_agenda (empresa_id, created_at desc);
create index importacoes_agenda_documento_idx on priv.importacoes_agenda (documento_id);
create index importacoes_agenda_versao_idx on priv.importacoes_agenda (versao_id);

create table priv.importacao_agenda_linhas (
  id                uuid primary key default core.uuid_v7(),
  empresa_id        uuid not null references core.empresas (id) on delete cascade,
  importacao_id     uuid not null,
  linha             int not null check (linha >= 1),  -- número da linha no Excel
  dados             jsonb not null check (jsonb_typeof(dados) = 'array'),  -- células como texto, na ordem das colunas: o original preservado
  valores           jsonb check (valores is null or jsonb_typeof(valores) = 'object'),  -- o que a confirmação grava (calculado pelo worker)
  resultado         text check (resultado in ('nova', 'duplicada', 'inconsistente', 'importada')),
  motivos           text[] not null default '{}',
  edital_id         uuid references pub.editais (id),
  item_id           uuid references pub.edital_itens (id),
  acompanhamento_id uuid,
  created_at        timestamptz not null default now(),
  foreign key (importacao_id, empresa_id) references priv.importacoes_agenda (id, empresa_id) on delete cascade,
  foreign key (acompanhamento_id, empresa_id) references priv.acompanhamentos (id, empresa_id) on delete cascade,
  unique (importacao_id, linha),
  check (resultado is distinct from 'nova' or edital_id is not null),
  check (resultado is distinct from 'importada' or acompanhamento_id is not null)
);
create index importacao_agenda_linhas_empresa_idx on priv.importacao_agenda_linhas (empresa_id);
create index importacao_agenda_linhas_acomp_idx on priv.importacao_agenda_linhas (acompanhamento_id) where acompanhamento_id is not null;

alter table priv.importacoes_agenda enable row level security;
alter table priv.importacao_agenda_linhas enable row level security;
create policy importacoes_agenda_select on priv.importacoes_agenda for select to vv_api
  using (deleted_at is null and core.has_permission(empresa_id, 'agenda', 'cadastrar'));
create policy importacao_agenda_linhas_select on priv.importacao_agenda_linhas for select to vv_api
  using (core.has_permission(empresa_id, 'agenda', 'cadastrar'));
grant select on priv.importacoes_agenda, priv.importacao_agenda_linhas to vv_api;  -- escrita só pelas funções abaixo
grant select on priv.importacoes_agenda to vv_worker;
grant update (status, erro, aba, abas_ignoradas, colunas, mapeamento, resumo, updated_at) on priv.importacoes_agenda to vv_worker;
grant select, insert, delete on priv.importacao_agenda_linhas to vv_worker;
grant update (valores, resultado, motivos, edital_id, item_id) on priv.importacao_agenda_linhas to vv_worker;
create trigger importacoes_agenda_updated_at before update on priv.importacoes_agenda for each row execute function core.set_updated_at();
-- As linhas não vão para a auditoria (milhares por arquivo, e o original fica guardado): o que entra na agenda é auditado na própria agenda.
-- Textos vindos do arquivo também não: numa aba sem cabeçalho, `colunas` seria uma linha de dados, e a auditoria não se apaga.
create trigger importacoes_agenda_audit after insert or update on priv.importacoes_agenda for each row execute function audit.registrar('empresa_id', 'colunas,aba,abas_ignoradas');
alter table priv.importacoes_agenda enable always trigger importacoes_agenda_audit;

-- Sem permissão, arquivo alheio ou inexistente: P0002 (404); validação e estado: 22023 (400).
create function priv.solicitar_importacao_agenda(p_empresa uuid, p_documento uuid)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid := core.uuid_v7();
  v_versao uuid;
  v_tipo text;
begin
  -- quem importa também vê os editais: a prévia diz quais foram encontrados
  if not core.has_permission(p_empresa, 'agenda', 'cadastrar') or not core.pode_ver_editais() then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select t.slug into v_tipo
    from priv.documentos d join pub.tipos_documento t on t.id = d.tipo_id
   where d.id = p_documento and d.empresa_id = p_empresa and d.deleted_at is null;
  if not found then
    raise exception 'arquivo não encontrado' using errcode = 'no_data_found';
  end if;
  if v_tipo <> 'agenda_planilha' then
    raise exception 'este arquivo não foi enviado como planilha da agenda' using errcode = 'invalid_parameter_value';
  end if;
  select id into v_versao from priv.documento_versoes
   where documento_id = p_documento and empresa_id = p_empresa and status_arquivo = 'liberado'
   order by versao desc limit 1;
  if v_versao is null then
    raise exception 'o arquivo ainda não foi liberado pela verificação (antivírus)' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from priv.importacoes_agenda where empresa_id = p_empresa and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'limite de importações por hora atingido' using errcode = 'program_limit_exceeded';
  end if;
  insert into priv.importacoes_agenda (id, empresa_id, documento_id, versao_id) values (v_id, p_empresa, p_documento, v_versao);
  perform ops.enfileirar('ler_importacao_agenda', p_empresa, jsonb_build_object('importacao_id', v_id), 'planilha:' || v_id);
  return v_id;
end;
$$;

-- Guarda o mapeamento confirmado pela pessoa e pede a prévia. Pode ser refeito até a confirmação.
create function priv.mapear_importacao_agenda(p_empresa uuid, p_importacao uuid, p_mapeamento jsonb)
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

-- Grava as linhas NOVAS. Reaproveita as funções da agenda (permissão, recálculo de prazos); o que já existe na agenda nunca é alterado,
-- nem pela linha que virou duplicada entre a prévia e a confirmação. p_mapeamento é o da prévia que a pessoa viu: se outra aba ou pessoa
-- refez a prévia nesse meio-tempo, recusa.
create function priv.confirmar_importacao_agenda(p_empresa uuid, p_importacao uuid, p_mapeamento jsonb)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_mapeamento jsonb;
  l record;
  v_ac uuid;
  v_novo boolean;
  v_itens int;
  v_resumo jsonb;
begin
  if not core.has_permission(p_empresa, 'agenda', 'cadastrar') or not core.pode_ver_editais() then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select status, mapeamento into v_status, v_mapeamento from priv.importacoes_agenda
   where id = p_importacao and empresa_id = p_empresa and deleted_at is null for update;
  if not found then
    raise exception 'importação não encontrada' using errcode = 'no_data_found';
  end if;
  if v_status <> 'previa' then
    raise exception 'a prévia desta importação não está pronta' using errcode = 'invalid_parameter_value';
  end if;
  if p_mapeamento is distinct from v_mapeamento then
    raise exception 'a prévia mudou depois que você abriu: confira de novo' using errcode = 'invalid_parameter_value';
  end if;
  -- item substituído por outra versão do edital depois da prévia: não entra
  update priv.importacao_agenda_linhas x set resultado = 'inconsistente', motivos = array_prepend('o edital mudou e este item foi substituído', motivos)
    from pub.edital_itens i
   where x.importacao_id = p_importacao and x.resultado = 'nova' and i.id = x.item_id and i.versao_final is not null;
  if not exists (select 1 from priv.importacao_agenda_linhas where importacao_id = p_importacao and resultado = 'nova') then
    raise exception 'nenhuma linha nova para importar' using errcode = 'invalid_parameter_value';
  end if;
  for l in select id, edital_id, item_id, valores from priv.importacao_agenda_linhas
            where importacao_id = p_importacao and resultado = 'nova' order by linha loop
    v_novo := not exists (select 1 from priv.acompanhamentos where empresa_id = p_empresa and edital_id = l.edital_id and deleted_at is null);
    v_itens := 0;
    v_ac := priv.acompanhar_edital(p_empresa, l.edital_id);
    if v_novo then
      -- dado do edital vence o da planilha; abertura da planilha só entra onde o edital não tem, e a confirmar
      update priv.acompanhamentos
         set portal = coalesce(portal, l.valores ->> 'portal'), link_disputa = coalesce(link_disputa, l.valores ->> 'link_disputa'),
             observacoes = l.valores ->> 'observacoes',
             abertura_origem = case when data_abertura is null and l.valores ? 'abertura' then 'manual' else abertura_origem end,
             data_abertura = coalesce(data_abertura, (l.valores ->> 'abertura')::timestamptz)
       where id = v_ac and created_at = now();  -- criado nesta transação: nunca o que outra pessoa criou no mesmo instante
    end if;
    if l.item_id is not null then
      v_itens := priv.criar_participacoes(p_empresa, v_ac, array[l.item_id]);
      if v_itens > 0 then
        update priv.participacoes
           set marca = l.valores ->> 'marca', modelo = l.valores ->> 'modelo', valor_unitario = (l.valores ->> 'valor_unitario')::numeric,
               observacoes = case when v_novo then null else l.valores ->> 'observacoes' end
         where empresa_id = p_empresa and item_id = l.item_id and deleted_at is null;
      end if;
    end if;
    update priv.importacao_agenda_linhas
       set acompanhamento_id = v_ac,
           resultado = case when v_novo or v_itens > 0 then 'importada' else 'duplicada' end,
           motivos = case when v_novo or v_itens > 0 then motivos else array_prepend('já está na agenda', motivos) end
     where id = l.id;
  end loop;
  select jsonb_build_object('lidas', count(*), 'novas', 0,
           'importadas', count(*) filter (where resultado = 'importada'),
           'duplicadas', count(*) filter (where resultado = 'duplicada'),
           'inconsistentes', count(*) filter (where resultado = 'inconsistente'))
    into v_resumo from priv.importacao_agenda_linhas where importacao_id = p_importacao;
  update priv.importacoes_agenda
     set status = 'confirmada', confirmada_por = core.usuario_atual(), confirmada_em = now(), resumo = v_resumo
   where id = p_importacao;
  return v_resumo;
end;
$$;

revoke all on function priv.solicitar_importacao_agenda(uuid, uuid), priv.mapear_importacao_agenda(uuid, uuid, jsonb),
  priv.confirmar_importacao_agenda(uuid, uuid, jsonb) from public;
grant execute on function priv.solicitar_importacao_agenda(uuid, uuid), priv.mapear_importacao_agenda(uuid, uuid, jsonb),
  priv.confirmar_importacao_agenda(uuid, uuid, jsonb) to vv_api;

-- migrate:down
drop function priv.confirmar_importacao_agenda(uuid, uuid, jsonb);
drop function priv.mapear_importacao_agenda(uuid, uuid, jsonb);
drop function priv.solicitar_importacao_agenda(uuid, uuid);
drop table priv.importacao_agenda_linhas;
drop table priv.importacoes_agenda;
delete from pub.tipos_documento where slug = 'agenda_planilha' and not exists (select 1 from priv.documentos d where d.tipo_id = pub.tipos_documento.id);
