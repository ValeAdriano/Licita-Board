-- Q-67: quem baixou proposta, declaração ou peça final fica registrado (documentos e editais já registravam). A API só assina a URL da chave devolvida aqui.

-- migrate:up
create table priv.arquivo_downloads (
  id          uuid primary key default core.uuid_v7(),
  empresa_id  uuid not null references core.empresas (id) on delete cascade,
  tipo        text not null check (tipo in ('proposta', 'declaracao', 'peca')),
  registro_id uuid not null,
  formato     text not null check (formato in ('docx', 'pdf')),
  usuario_id  uuid not null references core.usuarios (id),
  em          timestamptz not null default now(),
  ip          inet
);
create index arquivo_downloads_empresa_idx on priv.arquivo_downloads (empresa_id, em desc);
alter table priv.arquivo_downloads enable row level security;
create policy arquivo_downloads_select on priv.arquivo_downloads for select to vv_api using (core.has_permission(empresa_id, 'auditoria', 'visualizar'));
grant select on priv.arquivo_downloads to vv_api;  -- escrita só pela função
create trigger arquivo_downloads_audit after insert on priv.arquivo_downloads for each row execute function audit.registrar();
alter table priv.arquivo_downloads enable always trigger arquivo_downloads_audit;

-- Sem permissão, alheio, inexistente, ainda sem arquivo ou sem o formato pedido: P0002 (404).
create function priv.registrar_download_gerado(p_empresa uuid, p_tipo text, p_id uuid, p_formato text)
returns table (chave text, nome text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if core.has_permission(p_empresa, case p_tipo when 'peca' then 'juridico' else 'propostas' end, 'visualizar') then
    if p_tipo = 'proposta' then
      select case p_formato when 'pdf' then p.arquivo_pdf_chave else p.arquivo_chave end, 'proposta-v' || p.versao into chave, nome
        from priv.propostas p where p.id = p_id and p.empresa_id = p_empresa and p.status = 'final' and p.deleted_at is null;
    elsif p_tipo = 'declaracao' then
      select case p_formato when 'pdf' then d.arquivo_pdf_chave else d.arquivo_chave end, d.titulo into chave, nome
        from priv.declaracoes d where d.id = p_id and d.empresa_id = p_empresa and d.status = 'final' and d.deleted_at is null;
    elsif p_tipo = 'peca' then
      select case p_formato when 'pdf' then p.arquivo_pdf_chave else p.arquivo_chave end, p.tipo into chave, nome
        from priv.pecas p where p.id = p_id and p.empresa_id = p_empresa and p.status in ('final', 'protocolada', 'respondida');
    end if;
  end if;
  if chave is null then
    raise exception 'arquivo não encontrado' using errcode = 'no_data_found';
  end if;
  insert into priv.arquivo_downloads (empresa_id, tipo, registro_id, formato, usuario_id, ip)
  values (p_empresa, p_tipo, p_id, p_formato, core.usuario_atual(), core.ip_atual());
  return next;
end;
$$;
revoke all on function priv.registrar_download_gerado(uuid, text, uuid, text) from public;
grant execute on function priv.registrar_download_gerado(uuid, text, uuid, text) to vv_api;

-- migrate:down
drop function priv.registrar_download_gerado(uuid, text, uuid, text);
drop table priv.arquivo_downloads;
