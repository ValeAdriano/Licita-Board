# Roadmap e estado atual

Fonte para agentes saberem **onde estamos**. Atualizar ao abrir e ao fechar cada fase.

**Fase atual (revisto em 2026-11-26):** Fases 00 a 12 com núcleo no `main` em modo rápido (rodam no Docker); specs 00 a 12 aprovadas (Fase 05 em 2026-11-05). Desenvolvimento orquestrado pelo Paseo a partir de [`agents/fila.md`](agents/fila.md) ([`agents/orquestracao.md`](agents/orquestracao.md)). Stack: Docker + Postgres + API NestJS + front React (Untitled UI, PWA) + worker Python (ADR-011 a 020).
**Visão por marcos, MVP e sprints:** [`roadmap-marcos.md`](roadmap-marcos.md).
**Próximo passo (2026-12-07):** Fase 13 aprovada; seguir Q-51 (atos pós-disputa do PNCP), Q-52 (`.ics` por pessoa), Q-53 (termos dos portais), Q-51 (resultados PNCP), Q-52 (`.ics` por pessoa). Specs 07 §9 e 09 §6 aprovadas em 2026-12-23. Esperam decisões: Compras.gov.br, regras de prazo. Depois, seguir a fila ([`agents/fila.md`](agents/fila.md)); o Adriano decide o Compras.gov.br na Fase 04. Estado item a item das Fases 05 a 12 conferido contra o código em 2026-11-07 (seção de estado de cada spec). Em paralelo, dependem de fora do código: planilha atual da agenda e 30+ casos de prazo do jurídico (Fase 05), 50 editais da amostra (Fase 04), VPS, bucket S3 e ensaio de restauração (Fases 00 e 01), decisões do jurídico e do contador.

> A revisão 1 (Supabase) foi removida do repositório no PR 11; o estado anterior está na tag `revisao-1-supabase`.

| Onda | Fase | Nome | Horas est. | Spec | Status |
| --- | --- | --- | --- | --- | --- |
| 1 | 00 | Fundação técnica | ~40 h | [fase-00](specs/fase-00.md) · Em revisão | 🟡 banco, API, app, worker, CI e guardas no main; stack inteira roda no Docker (`scripts/dev-up.sh`); produção pronta em código e ensaiada localmente (`infra/compose.prod.yml`, `infra/deploy/`, `docs/operacao/producao.md`); falta: contratar a VPS e os serviços, Sentry, ameaças revisadas |
| 1 | 01 | Arquitetura, segurança e acessos | ~90 h | [fase-01](specs/fase-01.md) · Aprovada (revisão 2) | 🟡 PRs 1–11 e 3b no main; relatório escrito, **aguardando aceite**. CA-1 a CA-5, CA-7 e CA-8 COMPROVADOS (CA-5 sem teste em navegador); CA-6 PARCIAL (falta o ensaio real). PR 12 entregue (primeiro SUPERADMIN, Caddy com CSP no CI, telas de plataforma, exclusão e auditoria); resta infraestrutura (VPS, bucket, ensaio de restauração) |
| 2 | 02 | Empresas, representantes e produtos | ~50 h | [fase-02](specs/fase-02.md) · Aprovada | 🟡 banco, API e telas no main (modo rápido); A x B de todas as tabelas `priv` (58) e das rotas prontos; faltam decisões do jurídico/contador |
| 2 | 03 | Gestão documental e certidões | ~60 h | [fase-03](specs/fase-03.md) · Aprovada | 🟡 no main (modo rápido): repositório com quarentena e antivírus, versões, download auditado, alertas diários, pendência "Atualizar", atestados, checklist (regra pura); checklist por edital com banco, job, API e tela (Q-04a/b), ClamAV real ensaiado; falta retenção e o texto ME/EPP do jurídico |
| 2 | 05 | Agenda e prazos jurídicos ★ MVP | ~70 h | [fase-05](specs/fase-05.md) · Aprovada | 🟡 no main (modo rápido): banco, cálculo de prazos, API e telas (calendário, prazos, acompanhamento); alertas e "Prazo perdido" prontos; exportação CSV e diff de versões do edital na tela (Acompanhamento e Edital) prontos; e2e A x B das 20 rotas da Agenda pronto; importação de planilha pronta (2026-12-23, só com planilha sintética); aceite depende da planilha e dos 30 casos do jurídico |
| 3 | 04 | Motor de pesquisa (PNCP) | ~90 h | [fase-04](specs/fase-04.md) · Aprovada | 🟡 PNCP no main (modo rápido): coleta, arquivos, texto, relevância, API e telas; e2e A x B pronto (Q-23); upload manual pronto (Q-13b); ZIP seguro (Q-13a); falta Compras.gov.br (decisão), embeddings (decisão), upload manual (Q-13b) e a amostra de 50 editais |
| 4 | 06 | IA para análise técnica (veículos) | ~100 h | [fase-06](specs/fase-06.md) · Aprovada | 🟡 no main (requisitos, matriz por código, evidência do edital e texto de ficha privada conferidos automaticamente, produtos alternativos 6.4 ranqueados por código, aprovação, extração por IA pronta com chave por empresa); falta primeiro uso real da IA, sinalização jurídica (6.5) e gabarito de 20 editais |
| 5 | 07 | Formação de preços | ~50 h | [fase-07](specs/fase-07.md) · Aprovada | 🟡 no main (calculadora por código em Decimal, custos com sigilo por permissão, alçada com step-up, histórico comercial de preços vencedores do PNCP 7.5 no banco, worker, API e tela); falta empate ficto na tela; 🧾 tributos e ⚖️ percentuais pendentes |
| 5 | 08 | Propostas, declarações e habilitação | ~70 h | [fase-08](specs/fase-08.md) · Aprovada | 🟡 propostas no main (preço aprovado → validação 8.6 → conferência → aprovação → .docx e PDF finais com hash, imutáveis, e comprovante de envio ao portal 8.7); falta modelo oficial/papel timbrado, declarações e checklist 8.5 |
| 5 | 10a | Jurídico pré-disputa (10.2–10.3) | ~45 h | [fase-10](specs/fase-10.md) · Aprovada | 🟡 núcleo no main (base jurídica verificada, peças com fluxo, conferência de citações, final com hash e PDF, protocolo humano); minuta por IA (rascunho que o jurídico revisa; só cita fontes verificadas; desligada sem chave); recurso de terceiros com prazo de contrarrazões, alegações e contrarrazões ponto a ponto (10.6); parecer de viabilidade recursal com recomendação humana e peça de recurso (10.4/10.5); sugestões de esclarecimento e impugnação por IA com trecho literal, fundamento da base e viabilidade (10.2/10.3); banco de teses com conferência de citações, uso por peça e deferimento por tese (10.8) e indicadores do jurídico (10.9); a Fase 10 só espera o jurídico (fontes, modelos, prazos) |
| 6 | 09 | Disputas e resultados | ~35 h | [fase-09](specs/fase-09.md) · Aprovada | 🟡 no main (resultado por item, 20 status, gatilho da intenção de recurso, histórico pesquisável, sugestão do PNCP ao registrar resultado e documentos posteriores à disputa 9.5 com linha do tempo unificada e leitura nos anexos do contrato; modo sessão com alerta imediato da intenção de recurso) |
| 6 | 10b | Jurídico pós-disputa (10.4–10.9) | ~65 h | [fase-10](specs/fase-10.md) · Aprovada | 🟡 no main junto com a 10a (recurso de terceiros, viabilidade recursal, teses, indicadores; recurso e documentos da concorrente também por arquivo, Q-43); espera o jurídico (fontes, modelos, prazos) |
| 7 | 11 | Contratos, entregas e financeiro | ~60 h | [fase-11](specs/fase-11.md) · Aprovada | 🟡 núcleo no main (contratos e atas, itens, empenhos, fornecimento em 11 etapas, entregas parciais, financeiro, histórico, saldos e alertas calculados); notificações dos alertas, aviso e cadastro pré-preenchido a partir de "contratada", anexos por etapa e pedido de reajuste/reequilíbrio pelo jurídico; e-mail dos alertas coberto pelo relatório diário (Fase 12); upload direto na tela do contrato pronto (vincula ao liberar; falta ensaio com arquivo real) |
| 7 | 12 | Dashboard e relatórios | ~45 h | [fase-12](specs/fase-12.md) · Aprovada | 🟡 no main (painel com 13 indicadores por permissão, relatório comercial com margens e preços vencedores do PNCP, CSV e Excel de resultados/comercial/agenda, PDF por impressão, relatório diário por e-mail opt-in e busca avançada entre módulos) |
| 8 | 13 | Integrações e expansão | ~80 h+ | [fase-13](specs/fase-13.md) · Aprovada | 🟡 spec aprovada em 2026-12-07; 13.6 auditoria de qualidade (8 de 9 verificações), 13.3-a assinatura de calendário e 13.5 monitoramento de atos do PNCP no main; seguem, 13.5, 13.3 calendário |

## Dependências externas abertas

| Dependência | De quem | Bloqueia |
| --- | --- | --- |
| Planilha Excel atual da agenda | Operação VV | Aceite da importação (CA-7 da Fase 05); o importador já existe |
| Tabela de regras de prazo + 30 casos de teste | Jurídico VV | Fase 05 |
| Contrato operador/controlador (LGPD) | Jurídico VV | 1º cliente real |
| Parâmetros tributários | Contador | Fase 07 |
| 50 editais da amostra de cobertura | Operação VV | Aceite da Fase 04 |
| 20 editais de veículos com gabarito | Operação VV | Aceite da Fase 06 |
| Decisão ADR-007 | Adriano | Fechamento da Fase 00 |
| Primeiro deploy no Railway (`infra/railway/subir.sh`, ADR-022) ou provedor da VPS (São Paulo) e do S3 de produção | Adriano | Deploy da Fase 00 |
| Aceite do relatório da Fase 01 e confirmação do CA-1 (SUPERADMIN vê todas as empresas) | Adriano | Fechar a Fase 01 |
| Destino do projeto Supabase `gqrilopolbanlrdyrrsd` | Adriano | — (custo/limpeza) |
| Domínio e identidade visual (logo, ícones do PWA) | Adriano | PWA em produção (Fase 01) |
| Bucket S3 de backup em **outro provedor** (R2/B2) com versionamento e object lock; cofre para a senha de cifra do backup e a `VV_KEK` (duas pessoas) | Adriano | Backup em produção e o 1º ensaio real de restauração (CA-6 completo) |
