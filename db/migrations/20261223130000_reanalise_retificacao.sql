-- Fase 06 (critério do Prompt: "alteração do edital provoca reanálise"). Quando o edital é retificado, o worker derruba a aprovação técnica do que
-- mudou e refaz a análise; a pessoa confere de novo. Arquivo retirado do edital deixa de valer como evidência.

-- migrate:up
alter table priv.analises_item add column reaberta_versao int check (reaberta_versao > 0);  -- versão do edital que pediu a nova conferência; some ao aprovar
alter table pub.edital_arquivos add column retirado_na_versao int check (retirado_na_versao > 0);  -- a fonte deixou de listar o arquivo nesta versão
grant update (reaberta_versao) on priv.analises_item to vv_worker;
-- O que a fonte já tinha tirado antes desta migration (lista vazia não conta: pode ser falha da fonte). Os filhos de um ZIP saem com ele.
update pub.edital_arquivos f set retirado_na_versao = e.versao_atual
  from pub.editais e join pub.edital_versoes v on v.edital_id = e.id and v.versao = e.versao_atual
 where f.edital_id = e.id and f.url_origem is not null and jsonb_array_length(v.conteudo -> 'arquivos') > 0
   and not exists (select 1 from jsonb_array_elements(v.conteudo -> 'arquivos') l where l ->> 'url' = f.url_origem);

-- O texto que vale hoje: análise, relevância, sugestões, minutas e pareceres leem daqui. A busca na tela do edital segue mostrando tudo.
create view pub.trechos_vigentes with (security_invoker = true) as
  select t.id, t.edital_id, t.arquivo_id, t.pagina, t.ordem, t.texto, t.tsv from pub.trechos t join pub.edital_arquivos f on f.id = t.arquivo_id where f.retirado_na_versao is null;
grant select on pub.trechos_vigentes to vv_worker;

-- De qual versão o acompanhamento partiu, gravado na criação: marcar "conferido" antes da rodada do worker não cancela mais a reanálise nem o aviso.
create function priv.partir_da_versao_vista()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.retificacao_notificada_versao := coalesce(new.retificacao_notificada_versao, new.edital_versao_vista);
  return new;
end;
$$;
create trigger partir_da_versao_vista before insert on priv.acompanhamentos for each row execute function priv.partir_da_versao_vista();
update priv.acompanhamentos set retificacao_notificada_versao = edital_versao_vista where retificacao_notificada_versao is null;
alter table priv.acompanhamentos alter column retificacao_notificada_versao set not null;

-- aprovar_analise (migration 20261110100000): igual, trava a linha antes de ler o resumo e encerra o pedido de nova conferência.
create or replace function priv.aprovar_analise(p_empresa uuid, p_analise uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_resumo text;
begin
  if not core.has_permission(p_empresa, 'analises', 'aprovar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select resumo into v_resumo from priv.analises_item where id = p_analise and empresa_id = p_empresa for update;
  if not found then
    raise exception 'análise não encontrada' using errcode = 'no_data_found';
  end if;
  if v_resumo is null or v_resumo = 'PENDENTE' then
    raise exception 'só se aprova uma análise sem pendências (resolva os "A CONFIRMAR")' using errcode = 'invalid_parameter_value';
  end if;
  update priv.analises_item set aprovado_por = core.usuario_atual(), aprovado_em = now(), aprovado_resumo = v_resumo, reaberta_versao = null where id = p_analise;
end;
$$;

-- migrate:down
create or replace function priv.aprovar_analise(p_empresa uuid, p_analise uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_resumo text;
begin
  if not core.has_permission(p_empresa, 'analises', 'aprovar') then
    raise exception 'sem permissão' using errcode = 'insufficient_privilege';
  end if;
  select resumo into v_resumo from priv.analises_item where id = p_analise and empresa_id = p_empresa;
  if not found then
    raise exception 'análise não encontrada' using errcode = 'no_data_found';
  end if;
  if v_resumo is null or v_resumo = 'PENDENTE' then
    raise exception 'só se aprova uma análise sem pendências (resolva os "A CONFIRMAR")' using errcode = 'invalid_parameter_value';
  end if;
  update priv.analises_item set aprovado_por = core.usuario_atual(), aprovado_em = now(), aprovado_resumo = v_resumo where id = p_analise;
end;
$$;
alter table priv.acompanhamentos alter column retificacao_notificada_versao drop not null;
drop trigger partir_da_versao_vista on priv.acompanhamentos;
drop function priv.partir_da_versao_vista();
drop view pub.trechos_vigentes;
revoke update (reaberta_versao) on priv.analises_item from vv_worker;
alter table pub.edital_arquivos drop column retirado_na_versao;
alter table priv.analises_item drop column reaberta_versao;
