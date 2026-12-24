-- Q-68 (8.4): trechos literais do edital que falam em declaração, com arquivo e página. Só localiza por palavra: quem decide o que é exigido é a pessoa.

-- migrate:up
create function priv.trechos_declaracao(p_empresa uuid, p_acomp uuid)
returns table (lido boolean, trechos jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_edital uuid;
begin
  if core.has_permission(p_empresa, 'propostas', 'visualizar') then
    select a.edital_id into v_edital from priv.acompanhamentos a where a.id = p_acomp and a.empresa_id = p_empresa and a.deleted_at is null;
  end if;
  if v_edital is null then
    raise exception 'não encontrado' using errcode = 'no_data_found';
  end if;
  return query
  with linhas as (
    select f.tipo, f.titulo, f.id, t.pagina, t.ordem, l.n, left(btrim(l.linha), 400) as texto
      from pub.trechos_vigentes t join pub.edital_arquivos f on f.id = t.arquivo_id
     cross join lateral regexp_split_to_table(t.texto, '\n') with ordinality l (linha, n)
     where t.edital_id = v_edital and extensions.unaccent(normalize(l.linha, NFKC)) ~* '\mdeclarac(ao|oes)\M'
     order by f.tipo <> 'edital', f.titulo, f.id, t.ordem, l.n limit 200
  )
  select exists (select 1 from pub.trechos_vigentes t where t.edital_id = v_edital),
         coalesce((select jsonb_agg(jsonb_build_object('arquivo', x.titulo, 'pagina', x.pagina, 'texto', x.texto) order by x.tipo <> 'edital', x.titulo, x.id, x.ordem, x.n) from linhas x), '[]');
end;
$$;
revoke all on function priv.trechos_declaracao(uuid, uuid) from public;
grant execute on function priv.trechos_declaracao(uuid, uuid) to vv_api;

-- migrate:down
drop function priv.trechos_declaracao(uuid, uuid);
