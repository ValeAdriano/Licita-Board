# Fichas de termos dos portais (Fase 13, bloco 13.1, item Q-53)

- **Status:** pesquisa feita por agente em 2026-12-08. **Não é parecer jurídico.** Os pontos "a confirmar" dependem de decisão do Adriano/jurídico ou de resposta do portal.
- **Regras que valem:** regra 17 do AGENTS.md (nunca protocolar, enviar proposta ou dar lance); spec 13 §3 (raspagem de portal que exige login ou proíbe automação = nunca); RF-13.2 (nenhuma fonte entra sem base de uso registrada em `ops.fontes`).
- **Critério usado aqui:** contornar captcha, WAF/anti-bot ou login conta como "proíbe automação" na prática, mesmo sem cláusula escrita encontrada.

## 1. Achado principal: quanto já chega pelo PNCP

Amostra real da API de consulta do PNCP (`/api/consulta/v1/contratacoes/publicacao`, pregão eletrônico, publicações de 01 a 05/12/2026; 700 de 6.376 registros, 14 páginas). O campo `linkSistemaOrigem` diz de qual plataforma veio a contratação; `usuarioNome` diz qual sistema publicou.

| Plataforma (`linkSistemaOrigem`) | `usuarioNome` no PNCP | Registros na amostra | % |
| --- | --- | --- | --- |
| Compras.gov.br (`cnetmobile.estaleiro.serpro.gov.br`) | Compras.gov.br | 228 | 32,6% |
| sem link de origem (publicado por ERP: IPM, Betha, Elotech etc.) | vários | 210 | 30,0% |
| Portal de Compras Públicas (`www.portaldecompraspublicas.com.br`) | ECustomize Consultoria em Software S.A | 57 | 8,1% |
| BLL (`bllcompras.com`) | BLL Compras | 38 | 5,4% |
| BNC (`bnccompras.com`) | Bolsa Nacional De Compras - BNC | 22 | 3,1% |
| ComprasBR (`comprasbr.com.br`) | AZ INFORMATICA LTDA | 13 | 1,9% |
| Licitanet (`licitanet.com.br`) | Licitanet Licitações Eletrônicas LTDA | 13 | 1,9% |
| Licitações-e (Banco do Brasil) | não apareceu | 0 | 0% |
| DOM/SC | não é plataforma de disputa (é diário oficial) | n/a | n/a |

Leitura:

- **BLL, BNC, Portal de Compras Públicas, ComprasBR e Licitanet publicam no PNCP por integração própria.** O conector PNCP que já existe (`apps/worker/src/worker/pesquisa/`) já traz esses editais, com o link do processo na plataforma.
- **Ganho barato sem conector novo:** gravar o host de `linkSistemaOrigem` (e `usuarioNome`) para mostrar a plataforma de disputa no edital e no painel de cobertura. Isso mede a cobertura por portal sem tocar nos portais.
- **Limites da amostra:** 5 dias, só pregão (modalidade 6), primeiras páginas da ordenação da API (não é amostra aleatória); as consultas da modalidade 8 (dispensa) deram timeout e ficaram de fora. 30% dos registros não trazem link de origem (publicados por ERP); parte deles pode ter disputa em algum destes portais (3 mencionam o Portal de Compras Públicas no texto). Licitações-e ausente na amostra **não prova** ausência no PNCP.
- **Base legal (a confirmar com o jurídico):** a Lei 14.133/2021 manda divulgar o edital no PNCP (art. 54) e só admite plataforma privada mantida a integração com o PNCP (art. 175, §1º). A Lei 8.666 foi revogada, então processos novos de órgãos da administração direta, autarquias e fundações estão sob a 14.133. **Estatais da Lei 13.303 (caso do Banco do Brasil e de clientes do Licitações-e) podem não estar obrigadas ao PNCP**: não confirmado; é a lacuna que um conector Licitações-e cobriria.
- TCU, Acórdão 2.916/2025-Plenário: entre os pontos, exigir que a plataforma privada dê publicidade, em dados abertos, aos documentos do certame (item 9.1.1.4.10, lido só em trecho). Pode virar argumento para pedir acesso aos portais; alcance exato a confirmar com o jurídico.

## 2. Fichas

### 2.1 BLL Compras (Bolsa de Licitações e Leilões)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado** (só regulamento em PDF de imagem, não lido). `robots.txt` de `bll.org.br` (site institucional): `Allow: /` para `*`, `Content-Signal: search=yes, ai-train=no, use=reference`, bloqueia vários robôs de IA (inclusive ClaudeBot). `robots.txt` de `bllcompras.com` (sistema): não existe (404). |
| API pública / dados abertos | Não encontrado. |
| Login para ver edital | Busca pública em `bllcompras.com/Process/ProcessSearchPublic` sem login, **protegida por reCAPTCHA** (`publicSearch`). |
| Formato | HTML (ASP.NET); edital em anexo. |
| Limite de taxa | Não encontrado. |
| Campos | Não levantados (depende de acesso permitido). |
| Cobertura via PNCP | **Sim**: 5,4% da amostra, com link `bllcompras.com`. |
| Contato | Site `bll.org.br` (contato a levantar no rodapé/regulamento). |
| **Recomendação** | **Só via PNCP.** Conector próprio exigiria contornar captcha (proibido). Pedir convênio só se o PNCP mostrar lacuna (ex.: anexos ou esclarecimentos que não vão ao PNCP). |

### 2.2 BNC (Bolsa Nacional de Compras)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado** (regulamento 2026 em PDF de imagem, não lido). `robots.txt` de `bnc.org.br`: tudo liberado. `bnccompras.com`: sem `robots.txt` (404). |
| API pública / dados abertos | Não encontrado. |
| Login para ver edital | Busca pública sem login, **com reCAPTCHA** (mesmo sistema da BLL). |
| Formato | HTML; edital em anexo. |
| Limite de taxa | Não encontrado. |
| Campos | Não levantados. |
| Cobertura via PNCP | **Sim**: 3,1% da amostra. O site institucional diz que a plataforma é integrada ao PNCP. |
| Contato | `bnc.org.br` (WhatsApp +55 42 3026-4555 no rodapé). |
| **Recomendação** | **Só via PNCP** (mesmo motivo da BLL). |

### 2.3 Licitanet

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado**. `licitanet.com.br` responde **403** a acesso automatizado (inclusive ao `robots.txt`): há bloqueio anti-robô. |
| API pública / dados abertos | Não encontrado. |
| Login para ver edital | Não verificado (bloqueado). |
| Formato / taxa / campos | Não verificados. |
| Cobertura via PNCP | **Sim**: 1,9% da amostra. |
| Contato | A levantar no site (acesso manual). |
| **Recomendação** | **Só via PNCP.** O bloqueio já sinaliza que automação não é bem-vinda; conector só com convênio formal. |

### 2.4 ComprasBR (AZ Tecnologia em Gestão / AZ Informática)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado** (há "Regulamento ComprasBR" em PDF, não lido, e política de privacidade). `robots.txt`: `Allow: /`, `Disallow: /*.pdf`. |
| API pública / dados abertos | Não encontrado. |
| Login para ver edital | Não confirmado. A página "aviso de licitações" é cadastro para alerta por e-mail; o sistema fica em `app.comprasbr.com.br` (não verificado). |
| Formato / taxa / campos | Não verificados. |
| Cobertura via PNCP | **Sim**: 1,9% da amostra (publicado como "AZ INFORMATICA LTDA", link `comprasbr.com.br`). |
| Contato | `comprasbr.com.br/fale-conosco/`; empresa AZ Tecnologia em Gestão Ltda, CNPJ 24.598.492/0001-27 (conforme o site). |
| **Recomendação** | **Só via PNCP.** O `robots.txt` veta PDFs, que são justamente os editais. |

### 2.5 Portal de Compras Públicas (ECustomize Consultoria em Software S/A)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado** (só aviso de privacidade e política de cookies; o aviso não fala de robôs). `robots.txt`: `Allow: /`, mas **`Disallow` para os parâmetros de busca** (`Busca=`, `Objeto=`, `Orgao=`, `Abertura=`, `Publicacao=`, `OrderBy=` etc.): a busca não é para robôs. |
| API pública / dados abertos | **Existe API, sob pedido.** Página `/parceiros`: "API de Consulta Pública" de processos (foco em processos finalizados), acesso "mediante análise técnica e aprovação"; condições e pacotes apresentados na avaliação. Há também API para órgãos/ERPs (REST, JSON, token). |
| Login para ver edital | Pesquisa de processos pública sem login; abertura do edital não verificada. Sem captcha na página de busca. |
| Formato | API: REST/JSON (segundo a página). Site: HTML. |
| Limite de taxa | Não encontrado (sai da análise da parceria). |
| Campos | Não publicados; pedir na análise. |
| Cobertura via PNCP | **Sim**: a maior das cinco, 8,1% da amostra. |
| Contato | Formulário "Solicitar Análise de Parceria" em `/parceiros`; `comprador@portaldecompraspublicas.com.br`; 3003-5455 / 0800 730 5455; DPO: `atendimento@dponet.com.br`. CNPJ 09.397.355/0001-30. |
| **Recomendação** | **Pedir convênio (API de parceiro)** se o PNCP mostrar lacuna; enquanto isso, só via PNCP. A API declarada é de processos finalizados, então serve mais para resultados do que para captação. Custo possível: precisa de ok do Adriano (AGENTS.md §9). |

### 2.6 Licitações-e (Banco do Brasil)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado**. `www.licitacoes-e.com.br` e `licitacoes-e2.bb.com.br` respondem **403** a acesso automatizado (página anti-bot do BB); `www.bb.com.br` atrás de desafio Cloudflare. |
| API pública / dados abertos | Não encontrado. |
| Login para ver edital | Não verificado (bloqueado). Fonte não oficial diz que, desde 2024, licitações novas só entram no portal novo (`licitacoes-e2.bb.com.br`). |
| Formato / taxa / campos | Não verificados. |
| Cobertura via PNCP | **Não confirmada**: 0 na amostra. Usuários típicos incluem estatais (Lei 13.303), que podem não publicar no PNCP. |
| Contato | Não encontrado canal de API/convênio; a levantar com o BB (gerente de relacionamento ou ouvidoria). |
| **Recomendação** | **Pedir convênio** (única fonte da lista com lacuna provável fora do PNCP). Sem convênio: **não fazer** (anti-bot ativo). |

### 2.7 DOM/SC (Diário Oficial dos Municípios de SC, CIGA/FECAM)

| Item | Achado |
| --- | --- |
| Base de uso | Termos de uso: **não encontrado** (há "Normas de Publicação" e página LAI/LGPD). `robots.txt`: não existe (a URL devolve a página inicial). Diário oficial é publicação pública por natureza. |
| API pública / dados abertos | **Sim, dados abertos.** Portal CKAN `dados.ciga.sc.gov.br`: 433 conjuntos com a tag `DOMSC` ("Publicações - DOMSC"), um por mês, com ZIPs por faixa de horário (ex.: "Publicações de 01/12/2026 entre 00:00 e 11:59 (794)"), atualizados várias vezes ao dia. Licença **não informada** no metadado. A "API de Integração" do DOM (`?r=remote/...`) é para **publicar** e exige CPF/CNPJ + `X-Api-Key`: não serve para consulta. |
| Login para ver edital | Não: pesquisa pública com filtro `categoria:Licitações`. Conteúdo é o **aviso**; o edital costuma estar na plataforma de disputa. |
| Formato | ZIP (conteúdo interno não aberto nesta pesquisa: confirmar se JSON/CSV/HTML). API CKAN padrão (`/api/3/action/package_search`). |
| Limite de taxa | Não encontrado. |
| Campos | A confirmar abrindo um ZIP (fixture). |
| Cobertura via PNCP | Parcial e indireta: municípios de SC sob a 14.133 publicam o edital no PNCP; o DOM/SC traz o aviso (às vezes antes) e entidades que talvez não estejam integradas. Sobreposição não medida. |
| Contato | CIGA: `dom@consorciociga.gov.br`, 48 98406-1060. |
| **Recomendação** | **Conector (dados abertos CKAN)**, o único viável sem convênio. Antes: confirmar a licença dos dados com o CIGA e medir a sobreposição com o PNCP em SC. |

## 3. Recomendação de ordem

1. **Agora, sem conector novo:** gravar `linkSistemaOrigem`/`usuarioNome` do PNCP e mostrar a plataforma no painel de cobertura. Isso cobre BLL, BNC, Licitanet, ComprasBR e Portal de Compras Públicas e mede a lacuna real de cada um.
2. **DOM/SC por dados abertos (CKAN):** único conector viável sem convênio. Pré-requisitos: licença confirmada com o CIGA, medida da sobreposição com o PNCP e fixture gravada de um ZIP.
3. **Licitações-e: pedir convênio ao BB.** É a lacuna provável fora do PNCP (estatais). Sem convênio, não fazer.
4. **Portal de Compras Públicas: pedir a API de parceiro** só se o passo 1 mostrar lacuna relevante (custo pede ok).
5. **BLL, BNC, Licitanet, ComprasBR: só via PNCP.** Não fazer conector (captcha, anti-bot ou `robots.txt` contra PDFs).

## 4. O que falta confirmar (Adriano/jurídico ou portal)

- Texto dos regulamentos BLL, BNC e ComprasBR (PDFs de imagem; ler manualmente) e termos da Licitanet e do Licitações-e (sites bloqueiam acesso automatizado).
- Se estatais da Lei 13.303 estão obrigadas a publicar no PNCP (define o valor do Licitações-e).
- Licença dos dados abertos do CIGA (DOM/SC) e conteúdo dos ZIPs.
- Alcance do item 9.1.1.4.10 do Acórdão TCU 2.916/2025 (dados abertos das plataformas).
- Custo e condições da API de parceiro do Portal de Compras Públicas.

## 5. Plano de teste com fixture (para quando houver conector)

- **PNCP (passo 1):** gravar uma página real da consulta com registros de cada plataforma e testar a extração do host de `linkSistemaOrigem` (inclusive registro sem link).
- **DOM/SC:** gravar a resposta do `package_search`/`package_show` do CKAN e um ZIP pequeno; testar parse, filtro de categoria Licitações, deduplicação contra o PNCP e texto hostil no aviso (regra 16, ameaça T3).
- **Convênios (Licitações-e, PCP):** fixture a partir da documentação recebida; nada de rede real em teste.

## 6. Fontes (acesso em 2026-12-08)

- PNCP, API de consulta (amostra): https://pncp.gov.br/api/consulta/v1/contratacoes/publicacao?dataInicial=20261201&dataFinal=20261205&codigoModalidadeContratacao=6&pagina=1&tamanhoPagina=50
- PNCP, perguntas e respostas: https://www.gov.br/pncp/pt-br/pncp/perguntas-e-respostas
- PNCP, portais integrados (lista não carregou sem JavaScript): https://www.gov.br/pncp/pt-br/pncp/portais-integrados-ao-pncp
- PNCP, manual da API de consultas: https://www.gov.br/pncp/pt-br/acesso-a-informacao/manuais/ManualPNCPAPIConsultasVerso1.0.pdf
- TCU, Acórdão 2.916/2025-Plenário (PDF no Transferegov): https://www.gov.br/transferegov/pt-br/comunicados/arquivos-e-imagens/acordao_2916_2025.pdf/@@display-file/file
- TCU, notícia sobre plataformas privadas: https://portal.tcu.gov.br/imprensa/noticias/tcu-aponta-riscos-e-irregularidades-no-uso-de-plataformas-eletronicas-privadas-para-licitacoes
- BLL: https://bll.org.br/robots.txt · https://bllcompras.com/Process/ProcessSearchPublic?param1=0 · https://bll.org.br/wp-content/uploads/2026/10/Regulamento-BLL-2026.pdf
- BNC: https://bnc.org.br/robots.txt · https://bnccompras.com/Process/ProcessSearchPublic?param1=0 · https://bnc.org.br/wp-content/uploads/2026/07/Regulamento-BNC-2026.pdf
- Licitanet: https://licitanet.com.br/ (403)
- ComprasBR: https://comprasbr.com.br/robots.txt · https://comprasbr.com.br/aviso-de-licitacoes/ · https://comprasbr.com.br/wp-content/uploads/2024/11/Regulamento-ComprasBR.pdf
- Portal de Compras Públicas: https://www.portaldecompraspublicas.com.br/robots.txt · https://www.portaldecompraspublicas.com.br/processos · https://www.portaldecompraspublicas.com.br/parceiros · https://www.portaldecompraspublicas.com.br/aviso-privacidade
- Licitações-e: https://www.licitacoes-e.com.br/ (403) · https://licitacoes-e2.bb.com.br/ (403) · guia não oficial: https://effecti.com.br/licitacoes-e-banco-do-brasil
- DOM/SC: https://diariomunicipal.sc.gov.br/ · https://diariomunicipal.sc.gov.br/?r=site/page&view=integracao · https://dados.ciga.sc.gov.br/dataset/?tags=DOMSC · https://dados.ciga.sc.gov.br/api/3/action/package_show?id=domsc-publicacoes-de-12-2026
