# Ficha · API pública do PNCP para atos depois da disputa (insumo do 13.5-b)

- **Data:** 2026-12-08 · **Autor:** Claude Code (Q-51) · **Status:** referência, sem código.
- **Base de uso:** APIs públicas de consulta do PNCP (dados abertos, sem login). Mesmo cliente de `apps/worker/src/worker/pesquisa/http.py` (só https, host `pncp.gov.br`, taxa por host, sem seguir redirect).
- **Fixtures gravadas:** `apps/worker/tests/fixtures/pncp_atos/` (JSON real, público, reduzido; todos os fornecedores são PJ, nenhum CPF).

## 1. Fontes consultadas

| URL | O que veio |
| --- | --- |
| https://pncp.gov.br/api/pncp/v3/api-docs | OpenAPI da API "pncp" (detalhe por órgão/compra; é a que o worker já usa em `DETALHE`) |
| https://pncp.gov.br/api/consulta/v3/api-docs | OpenAPI da API de consulta (listagens por data; `CONSULTA` do worker) |
| https://pncp.gov.br/api/pncp/v1/tipos-documentos | Tabela de tipos de documento (fixture `tipos_documentos.json`) |
| https://www.gov.br/pncp/pt-br/central-de-conteudo/manuais | Lista: Manual de Integração v2.6 (https://pncp.gov.br/manual/pt-br/latest/) e Manual da API de Consultas v1.0 (PDF) |
| https://pncp.gov.br/manual/pt-br/latest/ | **Não carregou** (conexão recusada em 2026-12-08); conferir à mão antes do código |
| 17 GETs de dados (20 no total com os dois OpenAPI e a tabela de tipos; pausa de 2 a 3 s entre eles) | `/api/consulta/v1/atas/atualizacao` e, por compra, `arquivos`, `atas`, `contratos/contratacao`, `historico`, `itens/1/resultados` |

Nenhum limite de taxa publicado foi encontrado. Uma listagem de 30 dias em `/v1/atas` deu **504**; com 1 dia respondeu. Manter 2 req/s por host (padrão do `ClienteHttp`) e janelas curtas.

## 2. Identificadores

- Compra: `cnpj` (órgão, 14) + `ano` + `sequencial`; `numeroControlePNCP` = `{cnpj}-1-{seq:06}/{ano}` (o worker já extrai em `pesquisa/resultados.py::extrair_endereco_pncp`).
- Ata: `{compra}-{sequencialAta:06}`, ex.: `33663683000116-1-001446/2024-000001`.
- Contrato/empenho: `{cnpjÓrgãoContratante}-2-{seq:06}/{ano}`; liga à compra por `numeroControlePncpCompra` (e à ata por `numeroControlePncpAta`).
- Documento da compra: `sequencialDocumento` dentro da compra (URL `/pncp-api/v1/orgaos/{cnpj}/compras/{ano}/{seq}/arquivos/{n}`).

## 3. Endpoints úteis (todos GET, públicos)

Base `https://pncp.gov.br/api/pncp/v1/orgaos/{cnpj}`:

| Endpoint | Estruturado? | Campos que importam | Paginação |
| --- | --- | --- | --- |
| `/compras/{ano}/{seq}/arquivos` | Só metadado; o ato é o **arquivo** | `sequencialDocumento`, `tipoDocumentoId`/`Nome`, `titulo` (texto livre), `dataPublicacaoPncp`, `statusAtivo`, `url` | lista simples (aceita `pagina`/`tamanhoPagina`) |
| `/compras/{ano}/{seq}/arquivos/{n}` | binário | download do ato (passa pelo fluxo de arquivo da Fase 03 se for baixado) | — |
| `/compras/{ano}/{seq}/atas` | **Sim** | `numeroAtaRegistroPreco`, `anoAta`, `sequencialAta`, `dataAssinatura`, `dataVigenciaInicio/Fim`, `cancelado`, `dataCancelamento`, `dataPublicacaoPncp`, `numeroControlePNCP` | `data` + `totalPaginas`/`paginasRestantes` |
| `/compras/{ano}/{seq}/atas/{n}/arquivos` | metadado | arquivos da ata (tipo 11) | lista |
| `/contratos/contratacao/{ano}/{seq}?pagina=1` | **Sim** | `numeroContratoEmpenho`, `tipoContrato` (Contrato termo inicial, Empenho...), `dataAssinatura`, `dataVigenciaInicio/Fim`, `niFornecedor`, `tipoPessoa`, `valorGlobal`, `numeroControlePNCP`, `numeroControlePncpAta` | `pagina` **obrigatório**; `data` + totais |
| `/contratos/{ano}/{seq}/termos` e `/termos/{n}/arquivos` | Sim (termos aditivos, apostilamento, rescisão) | só interessa a Contratos (Fase 10), fora do 13.5 | — |
| `/compras/{ano}/{seq}/itens/{n}/resultados` | **Sim** | `dataResultado`, `niFornecedor`, `tipoPessoa`, valores homologados, `situacaoCompraItemResultadoNome` | lista; já coletado pela 7.5 (`pub.precos_historicos`) |
| `/compras/{ano}/{seq}/historico?pagina=&tamanhoPagina=` | Sim (log) | `categoriaLogManutencaoNome` (Contratação, Item, Resultado de Item, Documento de Contratação), `tipoLogManutencaoNome` (Inclusão, Retificação, Exclusão), `logManutencaoDataInclusao`, `documentoSequencial`, `documentoTipo`, `documentoTitulo`, `justificativa` | **trunca em 50 por página**; paginar sempre |

Base `https://pncp.gov.br/api/consulta/v1`:

| Endpoint | Uso | Observação |
| --- | --- | --- |
| `/atas/atualizacao?dataInicial&dataFinal&pagina&tamanhoPagina` | descobrir atas alteradas num dia (inclusive de compras antigas) | `tamanhoPagina` até 500; 1 dia = 5.050 atas (505 páginas de 10). **Nomes de campo diferentes da API pncp**: `numeroControlePNCPAta`, `numeroControlePNCPCompra`, `vigenciaInicio`, `objetoContratacao`. Filtro por `cnpj` existe |
| `/contratos/atualizacao` e `/contratos` | idem para contratos/empenhos | `cnpjOrgao` opcional, `tamanhoPagina` até 500 |
| `/contratacoes/atualizacao` | compras alteradas (exige `codigoModalidadeContratacao`) | `tamanhoPagina` até 50 |

## 4. Achados que mudam o desenho

1. **Não existe tipo de documento para adjudicação, decisão de recurso nem resposta a impugnação.** A tabela tem só `26 Termo/Ato de Homologação`, `27/28 Ata de sessão pública (eletrônica/presencial)`, `11 Ata de Registro de Preços`, `12 Contrato`, `17 Nota de Empenho`, `41 Pareceres` e `16 Outros Documentos`.
2. **Na prática o órgão usa `16 Outros Documentos` com título livre.** Fixture `arquivos_46523171000104_2024_111.json` (município, sistema SMARAPD): "IMPUGNACAO HALLBRA", "RESPOSTA IMPUGNACAO HALLBRA", "RESUMO TERMO DE JULGAMENTO", "HOMOLOGACAO E ADJUDICACAO", todos tipo 16, publicados 20 meses depois do edital. Classificar esses atos depende de **heurística no título**, então é "provável", nunca certo.
3. **Compras federais (Compras.gov.br) publicam no PNCP só o edital**; resposta a impugnação e esclarecimento ficam no Comprasnet (o próprio `informacaoComplementarCompra` manda para o "quadro informativo"). Para essas, o PNCP traz de estruturado só **ata de RP, contratos/empenhos e resultados por item** (fixtures da compra `33663683000116_2024_1446`).
4. **Homologação/adjudicação não vêm como campo de data** na compra; o sinal estruturado mais próximo é `dataResultado` do item (7.5) e `situacaoCompraItemResultadoNome`. O ato formal só aparece se o órgão subir o arquivo (tipo 26 ou 16).
5. `contratos/contratacao` traz **contratos de outros órgãos** (adesões à ata): 12 de 37 na compra `10882594000165_2024_537`. Filtrar por `orgaoEntidade.cnpj` igual ao órgão da compra, ou guardar como adesão.
6. O `historico` é o melhor detector de mudança barata: cada inclusão/exclusão de documento vira linha com data e `documentoSequencial`. Exclusões existem (documento retirado): o 13.5 precisa tratar `statusAtivo=false`.
7. Contratos e resultados podem ter `tipoPessoa = "PF"` (fornecedor pessoa física): `niFornecedor` vira CPF e `nomeRazaoSocialFornecedor` vira nome. Nas fixtures gravadas não houve PF; o código deve descartar/mascarar (mesma regra da 7.5).

## 5. Mapa para `priv.documentos_posteriores.tipo`

A tabela (migration `20261206100000`) tem 12 valores, não 9: `ata_sessao`, `habilitacao_propria`, `habilitacao_vencedora`, `decisao` (com `subtipo`), `adjudicacao`, `homologacao`, `ata_registro_precos`, `contrato`, `empenho`, `recurso_terceiro`, `contrarrazoes_terceiro`, `outro`.

| Tipo interno | Fonte no PNCP | Confiança |
| --- | --- | --- |
| `ata_sessao` | arquivo tipo 27/28 | certa (tipo explícito) |
| `homologacao` | arquivo tipo 26; ou tipo 16 com título "HOMOLOGA" | certa / provável |
| `adjudicacao` | tipo 16 com título "ADJUDICA" (às vezes junto: "HOMOLOGACAO E ADJUDICACAO" gera os dois ou só `homologacao`, decisão aberta) | provável |
| `ata_registro_precos` | `/compras/.../atas` (estruturado) ou arquivo tipo 11 | certa |
| `contrato` | `/contratos/contratacao/...` com `tipoContrato` ≠ Empenho (do mesmo órgão) | certa |
| `empenho` | idem com `tipoContrato.nome = "Empenho"` ou arquivo tipo 17 | certa |
| `decisao` + `subtipo=impugnacao` | tipo 16 com título "RESPOSTA" + "IMPUGNA" | provável |
| `decisao` + `subtipo=recurso` | tipo 16 com "DECISAO"/"JULGAMENTO" + "RECURSO" | provável |
| `decisao` + `subtipo=esclarecimento` | tipo 16 com "ESCLARECIMENTO" | provável |
| `recurso_terceiro`, `contrarrazoes_terceiro` | tipo 16 com "RECURSO"/"CONTRARRAZ" sem "DECISAO" | provável; exige `concorrente_cnpj`, que o PNCP não dá: fica `outro` |
| `habilitacao_propria`, `habilitacao_vencedora` | não vem do PNCP | só manual (9.5) |
| `outro` | tipo 16 sem casamento, tipo 41 (Pareceres), "TERMO DE JULGAMENTO" | — |

Impugnação do licitante (o pedido, não a resposta) também aparece como tipo 16; ela não tem tipo próprio em `documentos_posteriores` e vira `outro` ou é ignorada (decisão aberta no 13.5-b).
