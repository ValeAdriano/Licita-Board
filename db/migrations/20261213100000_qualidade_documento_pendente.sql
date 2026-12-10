-- Fase 13 · 13.6: a auditoria de qualidade (`documento_pendente`) conta o resultado já gravado do checklist por edital.
-- Só as colunas necessárias, nunca documento, validade ou aviso.

-- migrate:up
grant select (empresa_id, exigencia_id, situacao) on priv.checklist_resultados to vv_worker;

-- migrate:down
revoke select (empresa_id, exigencia_id, situacao) on priv.checklist_resultados from vv_worker;
