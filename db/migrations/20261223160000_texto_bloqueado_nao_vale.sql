-- Arquivo de edital que o antivírus passou a bloquear (o mesmo conteúdo, relido num ZIP trocado) não serve de evidência: a pessoa nem consegue abri-lo
-- para conferir. A view é a de 20261223130000, com mais um filtro.

-- migrate:up
create or replace view pub.trechos_vigentes with (security_invoker = true) as
  select t.id, t.edital_id, t.arquivo_id, t.pagina, t.ordem, t.texto, t.tsv from pub.trechos t join pub.edital_arquivos f on f.id = t.arquivo_id
   where f.retirado_na_versao is null and f.status_arquivo <> 'bloqueado';

-- migrate:down
create or replace view pub.trechos_vigentes with (security_invoker = true) as
  select t.id, t.edital_id, t.arquivo_id, t.pagina, t.ordem, t.texto, t.tsv from pub.trechos t join pub.edital_arquivos f on f.id = t.arquivo_id where f.retirado_na_versao is null;
