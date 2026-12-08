-- Ato vindo do PNCP só pode apontar para um domínio do PNCP (o link é exibido ao usuário). Revisão de segurança do 13.5-b3.

-- migrate:up
alter table priv.documentos_posteriores
  add constraint documentos_posteriores_pncp_link_chk
  check (origem <> 'pncp' or link_publico is null or link_publico ~ '^https://([a-z0-9-]+\.)*pncp\.gov\.br/') not valid;
alter table priv.documentos_posteriores validate constraint documentos_posteriores_pncp_link_chk;

-- migrate:down
alter table priv.documentos_posteriores drop constraint documentos_posteriores_pncp_link_chk;
