-- Q-69 (6.5): quem faz a análise técnica sinaliza um requisito ao jurídico (dúvida ou possível restrição). Vira sugestão de peça com a citação do
-- requisito e o motivo escrito pela pessoa; o jurídico aceita ou descarta, como já faz com as da IA. Sem fundamento nem viabilidade: isso é do jurídico.

-- migrate:up
create function priv.sinalizar_requisito(p_empresa uuid, p_requisito uuid, p_tipo text, p_motivo text)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_r record;
  v_limite timestamptz;
  v_status text;
begin
  select r.nome, left(r.citacao_edital, 1500) as trecho, r.pagina, p.acompanhamento_id,
         (select l.pagina_edital from priv.analise_linhas l where l.requisito_id = r.id and l.citacao_verificada limit 1) as pagina_conferida,
         exists (select 1 from priv.analise_linhas l where l.requisito_id = r.id and l.citacao_verificada) as confere
    into v_r
    from priv.requisitos_item r join priv.participacoes p on p.id = r.participacao_id and p.empresa_id = r.empresa_id
   where r.id = p_requisito and r.empresa_id = p_empresa and r.deleted_at is null and p.deleted_at is null and core.has_permission(p_empresa, 'analises', 'editar') for update of r;
  if not found then
    raise exception 'requisito não encontrado' using errcode = 'no_data_found';
  end if;
  if v_r.trecho is null then
    raise exception 'o requisito não tem citação do edital: sem o trecho o jurídico não tem o que analisar' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from priv.sugestoes_pecas s where s.acompanhamento_id = v_r.acompanhamento_id and s.empresa_id = p_empresa and s.tipo = p_tipo and s.trecho_edital = v_r.trecho and s.status in ('nova', 'aceita', 'intempestiva')) then
    raise exception 'este trecho já está com o jurídico' using errcode = 'invalid_parameter_value';
  end if;
  select e.data_limite_legal into v_limite from priv.agenda_eventos e where e.acompanhamento_id = v_r.acompanhamento_id and e.empresa_id = p_empresa and e.tipo = p_tipo;
  insert into priv.sugestoes_pecas (empresa_id, acompanhamento_id, tipo, titulo, trecho_edital, trecho_confere, pagina, duvida, prazo_legal, status)
  values (p_empresa, v_r.acompanhamento_id, p_tipo, left('Requisito técnico: ' || v_r.nome, 200), v_r.trecho, v_r.confere, coalesce(v_r.pagina_conferida, v_r.pagina), btrim(p_motivo), v_limite,
          case when v_limite < now() then 'intempestiva' else 'nova' end)
  returning status into v_status;
  return v_status;
end;
$$;
revoke all on function priv.sinalizar_requisito(uuid, uuid, text, text) from public;
grant execute on function priv.sinalizar_requisito(uuid, uuid, text, text) to vv_api;

-- migrate:down
drop function priv.sinalizar_requisito(uuid, uuid, text, text);
