# CLAUDE.md · VV Licitações

As regras do projeto valem para todos os agentes e estão em `AGENTS.md`, importado abaixo. **Modo atual: desenvolvimento rápido, tudo na `dev`, sem PR, sem CI, revisores só nas exceções (AGENTS.md §0).** Este arquivo só acrescenta o que é específico do Claude Code.

@AGENTS.md

## Específico do Claude Code

### Como começar uma sessão

0. Leia `docs/agents/COMECE-AQUI.md` (estado real e próximos passos). **Conta pessoal do Adriano = `acsvalefilho@gmail.com`: nunca teste com ela** (AGENTS.md regra 19); use `scripts/criar-usuario-teste.sh`.
1. Leia `docs/roadmap.md` para saber a fase atual e `docs/agents/em-andamento.md` para ver se outro agente está mexendo na mesma área.
2. Se a tarefa for de uma fase, leia a spec dela em `docs/specs/`. Sem spec `Aprovada`, a única tarefa possível é escrever/ajustar a spec.
3. Não use plan mode nem peça aprovação de plano: decida e execute (AGENTS.md §0).

### Comandos do projeto (`.claude/commands/`)

São finos: cada um aponta para um prompt neutro em `docs/agents/prompts/`, que qualquer outro agente também usa. Os do dia a dia: `/kickoff` (reconhecimento, sem código), `/item Q-NN` (executa um item da fila) e `/handoff` (passa o bastão).

### Subagentes (`.claude/agents/`)

- `revisor-migration` — revisa SQL, RLS e grants. Obrigatório nas exceções do AGENTS.md §0; fora delas, só sob pedido.
- `revisor-seguranca` — revisa um diff contra o modelo de ameaças e o ASVS L2 resumido. Obrigatório nas exceções do AGENTS.md §0; fora delas, só sob pedido.
- `auditor-fase` — confere critérios de aceite de uma fase contra evidências reais e aponta lacunas. Só sob pedido.

### Hooks (`.claude/hooks/guard.py`)

Bloqueiam antes de executar: credencial de banco/S3/chave-mestra/service role em `apps/web`, credencial de `vv_worker`/`vv_owner` em `apps/api`, edição de `.env` reais, edição de migration já commitada na `dev` ou no `main` (`db/migrations/`), RLS desligado, `float` em `rules/`. Pedem confirmação no que publica (push na `producao`, `railway` fora de leitura, `infra/railway/subir.sh`) e em comandos destrutivos (`git push --force`, `docker compose down -v`, `docker volume rm`, `dbmate drop`, comandos de produção, `drop database`, `rm -rf /`...). Se um hook bloquear, **não contorne**: explique ao Adriano e peça orientação.

### Testes em blocos e hooks de teste (setup `claude-setup`, 2026-11-26)

- Alvos: `make test-file F=<arquivo>`, `make test-block B=<nome>` (blocos em `.claude/test-blocks.tsv`), `make test-changed`, `make test-all`. O roteador `.claude/bin/test-monorepo.sh` manda cada arquivo para o app certo (web/api: `vitest related`; worker: `pytest` do `test_<módulo>.py`). `db/`, `infra/` e e2e não rodam no automático: use os blocos com banco abaixo.
- Hooks: ao editar código, roda os testes relacionados (só as falhas voltam); ao encerrar o turno, roda os afetados pelo diff. Desligar o do encerramento: `touch .claude/NO_STOP_TESTS`.
- Trava: sem `.claude/ALLOW_TESTS` (fora do git, só nesta máquina) nenhum teste roda. Worktrees de workers não têm a trava, então lá os hooks não rodam.
- Os agentes e as regras gerais vêm do claude-kit (`~/.claude/kit`): `explorador`, `testador`, `implementador`, `revisor`, mais `ui-designer` e a skill `design-guide`. **O modo rápido (AGENTS.md §0) vence as regras gerais do kit**: tudo na `dev`, sem branch de tarefa, e o `revisor` só nas exceções do AGENTS.md §0 ou quando o Adriano pedir. Para levar a `dev` ao `main` (só quando o Adriano pedir): `git switch main && git merge --ff-only dev && git push`, depois volte para a `dev`. O `/integrar` do kit não serve aqui: ele espera uma branch de tarefa.

### Testes por setor

Durante o trabalho, rode só o setor (`make test-block B=<bloco>`); `make test-all` só no fim. Ele **não** inclui banco: se mexeu em `db/`, na API ou em job do worker, rode também o bloco com banco.

| Setor | Pastas | Sem banco | Com banco (só Docker aberto) |
| --- | --- | --- | --- |
| web | `apps/web` | `web`, `web-checks` (lint + tipos) | — |
| api | `apps/api` | `api`, `api-checks` | `api-e2e` |
| worker | `apps/worker` | `worker` (pula os de banco), `worker-rules` (cobertura), `worker-checks` | `worker-db` |
| banco | `db/` | `isolamento` (só confere se cada tabela tem teste) | `db` (pgTAP e rollback das migrations) |
| guardas | `scripts/`, `.claude/hooks` | `guardas` | — |

Os blocos com banco usam `scripts/test-banco.sh`: Postgres descartável em porta livre, sem mexer nas senhas da stack de dev, e podem rodar em paralelo.

### Docker

Nada fica no ar: ao terminar, `docker compose down` (nunca `-v`). Os containers `supabase_*_eixo-v2` são de outro projeto.

### Só com confirmação do Adriano

- Produção é o Railway (projeto `vv-licitacoes`): push ou merge na branch `producao` (publica), variáveis, serviços, banco, `railway config apply` e `infra/railway/subir.sh`.

### Supabase (revisão 1, descontinuado)

O projeto saiu do Supabase (ADR-011). Não use o MCP do Supabase para nada além de leitura, e só se o Adriano pedir. O projeto remoto `gqrilopolbanlrdyrrsd` aguarda decisão (pausar ou excluir).

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).
