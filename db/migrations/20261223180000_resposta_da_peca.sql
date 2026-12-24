-- Fase 05/10 (Q-65): o prazo da resposta da Administração nasce da peça protocolada (spec 05, "gerados pela peça protocolada"), sem botão.
-- ⚖️ A regra (3 dias úteis, art. 164, parágrafo único) continua a de pub.regras_prazo, não validada pelo jurídico: aqui só se lança o fato.

-- migrate:up
-- A agenda tem UM evento deste tipo por licitação. Com duas peças sem resposta vale a mais antiga (vence antes); respondida ela, vale a seguinte.
-- Prazo em aberto que uma pessoa lançou (pedido feito fora do sistema, ato do PNCP) ou ajustou à mão não é trocado pelo de uma peça.
-- shortcut: enquanto ele estiver aberto a peça não tem prazo próprio na agenda; se isso pesar, permitir um evento por peça.
create function priv.lancar_resposta_da_peca()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ev record;
  v_base timestamptz;
  v_novo text;
begin
  -- o acompanhamento antes dos eventos: a mesma ordem de worker/agenda.py
  perform 1 from priv.acompanhamentos where id = new.acompanhamento_id and empresa_id = new.empresa_id for no key update;
  select e.id, e.status, e.base_data, e.data_limite_legal, e.origem_prazo, e.status in ('protocolado', 'respondido', 'dispensado', 'prazo_perdido') as concluido,
         exists (select 1 from priv.pecas p where p.acompanhamento_id = e.acompanhamento_id and p.empresa_id = e.empresa_id and p.tipo in ('esclarecimento', 'impugnacao') and p.protocolado_em = e.base_data) as da_peca
    into v_ev
    from priv.agenda_eventos e where e.acompanhamento_id = new.acompanhamento_id and e.empresa_id = new.empresa_id and e.tipo = 'resposta_administracao' for no key update;
  if v_ev.id is not null and not v_ev.concluido and not v_ev.da_peca then
    return null;
  end if;
  if new.status = 'protocolada' then
    if v_ev.id is not null and not v_ev.concluido and (v_ev.base_data <= new.protocolado_em or v_ev.origem_prazo = 'manual') then
      return null;
    end if;
    v_base := new.protocolado_em;
  else
    if v_ev.id is null then
      return null;
    end if;
    select min(p.protocolado_em) into v_base from priv.pecas p
     where p.acompanhamento_id = new.acompanhamento_id and p.empresa_id = new.empresa_id and p.status = 'protocolada' and p.tipo in ('esclarecimento', 'impugnacao');
    if v_base is not null and v_base = v_ev.base_data then
      return null;
    end if;
  end if;

  if v_ev.id is null then
    insert into priv.agenda_eventos (empresa_id, acompanhamento_id, tipo, base_data) values (new.empresa_id, new.acompanhamento_id, 'resposta_administracao', v_base);
  else
    v_novo := case when v_base is not null and v_ev.concluido then 'sugerido' when v_base is null and not v_ev.concluido then 'respondido' else v_ev.status end;
    if v_novo <> v_ev.status then
      insert into priv.agenda_evento_historico (empresa_id, evento_id, campo, antes, depois, motivo)
      values (new.empresa_id, v_ev.id, 'status', v_ev.status, v_novo, case when v_base is null then 'resposta registrada na peça' else 'peça aguardando resposta do órgão' end);
    end if;
    if v_base is null then
      update priv.agenda_eventos set status = v_novo where id = v_ev.id;
      return null;
    end if;
    -- outra peça, outro prazo: o limite antigo e os avisos dele não valem mais
    if v_ev.data_limite_legal is not null then
      insert into priv.agenda_evento_historico (empresa_id, evento_id, campo, antes, depois, motivo)
      values (new.empresa_id, v_ev.id, 'data_limite_legal', v_ev.data_limite_legal::text, null, 'passa a contar de outra peça protocolada');
    end if;
    update priv.agenda_eventos set status = v_novo, base_data = v_base, data_limite_legal = null, data_interna_recomendada = null, origem_prazo = 'regra' where id = v_ev.id;
    delete from priv.agenda_alertas where evento_id = v_ev.id;
  end if;
  perform ops.enfileirar('calcular_prazos', new.empresa_id, jsonb_build_object('acompanhamento_id', new.acompanhamento_id),
                         'calc:' || new.acompanhamento_id || ':' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSUS'));
  return null;
end;
$$;
revoke all on function priv.lancar_resposta_da_peca() from public;

create trigger pecas_resposta_administracao after update of status on priv.pecas for each row
  when (new.acompanhamento_id is not null and new.tipo in ('esclarecimento', 'impugnacao') and new.status in ('protocolada', 'respondida') and new.status is distinct from old.status)
  execute function priv.lancar_resposta_da_peca();

-- migrate:down
drop trigger pecas_resposta_administracao on priv.pecas;
drop function priv.lancar_resposta_da_peca();
