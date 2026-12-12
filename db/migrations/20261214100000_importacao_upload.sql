-- Fase 04 · Q-13b (spec 04 §13): importação de edital por upload. O PDF entra pelo upload seguro da Fase 03 como documento
-- `edital_manual`; a pessoa digita os campos mínimos; o worker grava em `pub` pela fonte `manual` (inativa, nunca coletada).
-- Decisão do Adriano (2026-12-12): o edital vai para `pub`, visível a todas as empresas, sem a empresa que enviou.

-- migrate:up
insert into pub.tipos_documento (slug, nome, pasta, exige_validade, emissor_url, ordem)
values ('edital_manual', 'Edital enviado manualmente', 'licitacao', false, null, 395)
on conflict (slug) do nothing;

alter table ops.fontes drop constraint fontes_tipo_integracao_check;
alter table ops.fontes add constraint fontes_tipo_integracao_check
  check (tipo_integracao in ('api_oficial', 'dados_abertos', 'feed', 'pagina', 'manual'));
insert into ops.fontes (slug, nome, url_base, tipo_integracao, ativa, status)
values ('manual', 'Enviado manualmente', 'https://localhost', 'manual', false, 'desativada')
on conflict (slug) do nothing;

-- Arquivo enviado não tem endereço de origem.
alter table pub.edital_arquivos alter column url_origem drop not null;
-- o índice antigo (edital, url, sha) não colide com url nula: o mesmo arquivo enviado entra uma vez só
create unique index edital_arquivos_enviado_uk on pub.edital_arquivos (edital_id, sha256) where url_origem is null;

alter table priv.importacoes add column documento_id uuid;
alter table priv.importacoes add column dados jsonb check (dados is null or (jsonb_typeof(dados) = 'object' and pg_column_size(dados) <= 100000));
alter table priv.importacoes add foreign key (documento_id, empresa_id) references priv.documentos (id, empresa_id);
alter table priv.importacoes drop constraint importacoes_check;
alter table priv.importacoes add constraint importacoes_check
  check ((tipo = 'url' and url is not null) or (tipo = 'upload' and documento_id is not null and dados is not null));

-- O worker só muda o andamento do pedido (antes podia mudar empresa, documento e dados, com BYPASSRLS).
revoke update on priv.importacoes from vv_worker;
grant update (status, edital_id, erro, updated_at) on priv.importacoes to vv_worker;

-- Upload pela função antiga (com chave de arquivo solta) deixa de existir: só por documento liberado.
create or replace function priv.solicitar_importacao(p_empresa uuid, p_tipo text, p_url text, p_arquivo_chave text)
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_id uuid := core.uuid_v7();
  v_host text;
begin
  if not core.has_permission(p_empresa, 'editais', 'cadastrar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  if p_tipo <> 'url' then
    raise exception 'tipo inválido: envie o arquivo pelo upload de edital' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from priv.importacoes where empresa_id = p_empresa and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'limite de importações por hora atingido' using errcode = 'program_limit_exceeded';
  end if;
  v_host := lower((regexp_match(coalesce(p_url, ''), '^https://([a-z0-9.-]+)(?::443)?(?:/|$)', 'i'))[1]);
  if v_host is null or not exists (
       select 1 from ops.fontes f where f.ativa and v_host = any (f.hosts_permitidos)
                                      or (f.ativa and exists (select 1 from unnest(f.hosts_permitidos) h where v_host like '%.' || h))) then
    raise exception 'endereço não permitido para importação' using errcode = 'invalid_parameter_value';
  end if;
  insert into priv.importacoes (id, empresa_id, tipo, url) values (v_id, p_empresa, 'url', p_url);
  perform ops.enfileirar('importar_edital', p_empresa, jsonb_build_object('importacao_id', v_id), 'importar:' || v_id);
  return v_id;
end;
$$;

-- O worker copia a versão liberada para o bucket público do edital.
grant select (sha256, tamanho, tipo_real) on priv.documento_versoes to vv_worker;

-- Pedido de importação por arquivo. Sem permissão, documento alheio ou inexistente: P0002 (404); validação: 22023 (400).
create function priv.solicitar_importacao_arquivo(
  p_empresa uuid, p_documento uuid, p_cnpj text, p_orgao text, p_uf text, p_municipio text,
  p_numero text, p_objeto text, p_abertura timestamptz, p_link text
)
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
  v_cnpj text := regexp_replace(coalesce(p_cnpj, ''), '\D', '', 'g');
begin
  if not core.has_permission(p_empresa, 'editais', 'cadastrar') then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  select t.slug into v_tipo
    from priv.documentos d join pub.tipos_documento t on t.id = d.tipo_id
   where d.id = p_documento and d.empresa_id = p_empresa and d.deleted_at is null;
  if not found then
    raise exception 'arquivo não encontrado' using errcode = 'no_data_found';
  end if;
  if v_tipo <> 'edital_manual' then
    raise exception 'este arquivo não foi enviado como edital' using errcode = 'invalid_parameter_value';
  end if;
  select id into v_versao from priv.documento_versoes
   where documento_id = p_documento and empresa_id = p_empresa and status_arquivo = 'liberado'
   order by versao desc limit 1;
  if v_versao is null then
    if exists (select 1 from priv.documento_versoes where documento_id = p_documento and empresa_id = p_empresa and status_arquivo = 'quarentena') then
      raise exception 'o arquivo ainda está em verificação (antivírus); tente de novo em instantes' using errcode = 'invalid_parameter_value';
    end if;
    raise exception 'o arquivo foi bloqueado na verificação ou ainda não foi enviado' using errcode = 'invalid_parameter_value';
  end if;
  if v_cnpj !~ '^[0-9]{14}$' then
    raise exception 'CNPJ do órgão inválido' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(coalesce(p_orgao, ''))) not between 2 and 300 then
    raise exception 'nome do órgão inválido' using errcode = 'invalid_parameter_value';
  end if;
  if coalesce(p_uf, '') !~ '^[A-Z]{2}$' then
    raise exception 'UF inválida' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(coalesce(p_municipio, ''))) not between 2 and 120 then
    raise exception 'município inválido' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(coalesce(p_numero, ''))) not between 1 and 80 then
    raise exception 'número do edital inválido' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(btrim(coalesce(p_objeto, ''))) not between 10 and 20000 then
    raise exception 'descreva o objeto (de 10 a 20 mil caracteres)' using errcode = 'invalid_parameter_value';
  end if;
  if p_abertura is null then
    raise exception 'informe a data de abertura' using errcode = 'invalid_parameter_value';
  end if;
  if p_link is not null and (p_link !~ '^https://[^\s]+$' or char_length(p_link) > 500) then
    raise exception 'link oficial inválido (use https)' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from priv.importacoes where empresa_id = p_empresa and created_at > now() - interval '1 hour') >= 20 then
    raise exception 'limite de importações por hora atingido' using errcode = 'program_limit_exceeded';
  end if;
  insert into priv.importacoes (id, empresa_id, tipo, documento_id, dados)
  values (v_id, p_empresa, 'upload', p_documento, jsonb_build_object(
    'versao_id', v_versao, 'cnpj', v_cnpj, 'orgao', btrim(p_orgao), 'uf', p_uf, 'municipio', btrim(p_municipio),
    'numero', btrim(p_numero), 'objeto', btrim(p_objeto), 'abertura', p_abertura, 'link', p_link));
  perform ops.enfileirar('importar_edital', p_empresa, jsonb_build_object('importacao_id', v_id), 'importar:' || v_id);
  return v_id;
end;
$$;
revoke all on function priv.solicitar_importacao_arquivo(uuid, uuid, text, text, text, text, text, text, timestamptz, text) from public;
grant execute on function priv.solicitar_importacao_arquivo(uuid, uuid, text, text, text, text, text, text, timestamptz, text) to vv_api;

-- migrate:down
-- ATENÇÃO: com editais já gravados pela fonte `manual`, a volta da check de ops.fontes falha; apague-os antes.
drop function priv.solicitar_importacao_arquivo(uuid, uuid, text, text, text, text, text, text, timestamptz, text);
revoke select (sha256, tamanho, tipo_real) on priv.documento_versoes from vv_worker;
revoke update (status, edital_id, erro, updated_at) on priv.importacoes from vv_worker;
grant update on priv.importacoes to vv_worker;
drop index pub.edital_arquivos_enviado_uk;
delete from priv.importacoes where tipo = 'upload';
alter table priv.importacoes drop constraint importacoes_check;
alter table priv.importacoes add constraint importacoes_check
  check ((tipo = 'url' and url is not null) or (tipo = 'upload' and arquivo_chave is not null));
alter table priv.importacoes drop column dados;
alter table priv.importacoes drop column documento_id;
-- arquivos sem url_origem (enviados) impedem voltar o not null: apague-os antes, se houver
alter table pub.edital_arquivos alter column url_origem set not null;
delete from ops.fontes where slug = 'manual' and not exists (select 1 from pub.editais e where e.fonte_id = ops.fontes.id);
alter table ops.fontes drop constraint fontes_tipo_integracao_check;
alter table ops.fontes add constraint fontes_tipo_integracao_check
  check (tipo_integracao in ('api_oficial', 'dados_abertos', 'feed', 'pagina'));
delete from pub.tipos_documento where slug = 'edital_manual' and not exists (select 1 from priv.documentos d where d.tipo_id = pub.tipos_documento.id);
