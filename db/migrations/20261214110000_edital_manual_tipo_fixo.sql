-- Fase 04 · Q-13b, revisão de segurança: o edital enviado é publicado em `pub` para todas as empresas, de forma irreversível.
-- Trocar o tipo de um documento privado (contrato social, balanço) para `edital_manual` o publicaria. Aqui o tipo fica fixo:
-- documento `edital_manual` nasce assim e nunca muda de tipo, nem outro documento vira `edital_manual`. O worker reconfere
-- o tipo e a exclusão na hora de publicar (precisa ler `tipo_id`).

-- migrate:up
create function priv.edital_manual_tipo_fixo()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_manual uuid := (select id from pub.tipos_documento where slug = 'edital_manual');
begin
  if new.tipo_id is distinct from old.tipo_id and (old.tipo_id = v_manual or new.tipo_id = v_manual) then
    raise exception 'o tipo "Edital enviado manualmente" não pode ser trocado; envie o arquivo de novo' using errcode = 'invalid_parameter_value';
  end if;
  return new;
end;
$$;
create trigger documentos_edital_manual_tipo_fixo before update of tipo_id on priv.documentos
  for each row execute function priv.edital_manual_tipo_fixo();

grant select (tipo_id) on priv.documentos to vv_worker;

-- migrate:down
revoke select (tipo_id) on priv.documentos from vv_worker;
drop trigger documentos_edital_manual_tipo_fixo on priv.documentos;
drop function priv.edital_manual_tipo_fixo();
