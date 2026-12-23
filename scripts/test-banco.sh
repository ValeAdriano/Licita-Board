#!/usr/bin/env bash
# Roda um setor de teste que precisa de banco num Postgres descartável (container próprio, porta livre).
# Não toca na stack de dev nem nas senhas dela. Uso: scripts/test-banco.sh pgtap|e2e|worker
set -euo pipefail
cd "$(dirname "$0")/.."

SETOR="${1:-}"
case "$SETOR" in pgtap|e2e|worker) ;; *) echo "uso: scripts/test-banco.sh pgtap|e2e|worker" >&2; exit 2 ;; esac

IMG=vv-licitacoes-postgres:latest
NOME="vv-pg-teste-$SETOR-$$"
senha() { openssl rand -hex 16; }
trap 'docker rm -fv "$NOME" >/dev/null 2>&1 || true' EXIT

docker image inspect "$IMG" >/dev/null 2>&1 || docker build --build-arg COM_PGTAP=1 -t "$IMG" ./db
export PGHOST=127.0.0.1 PGUSER=postgres PGPASSWORD="$(senha)"
export VV_OWNER_PASSWORD="$(senha)" VV_API_PASSWORD="$(senha)" VV_WORKER_PASSWORD="$(senha)"
POSTGRES_PASSWORD="$PGPASSWORD" VV_DB=vv docker run -d --name "$NOME" -p 127.0.0.1::5432 \
  -e POSTGRES_PASSWORD -e VV_OWNER_PASSWORD -e VV_API_PASSWORD -e VV_WORKER_PASSWORD -e VV_DB "$IMG" >/dev/null
PGPORT="$(docker port "$NOME" 5432/tcp | head -1 | sed 's/.*://')"; export PGPORT
pronto=0
for _ in $(seq 60); do psql -X -q -d vv -c 'select 1' >/dev/null 2>&1 && { pronto=1; break; }; sleep 1; done
[ "$pronto" = 1 ] || { echo "Postgres de teste não subiu:" >&2; docker logs --tail 20 "$NOME" >&2; exit 1; }

if [ "$SETOR" = pgtap ]; then db/scripts/test-local.sh; exit; fi

# e2e e worker só precisam das migrations e dos helpers (schema tests), não da suíte pgTAP inteira.
export VV_DB=vv_test
psql -X -q -v ON_ERROR_STOP=1 -d postgres -f db/init/01_papeis.sql.inc >/dev/null
DATABASE_URL="postgres://vv_owner:$VV_OWNER_PASSWORD@$PGHOST:$PGPORT/vv_test?sslmode=disable" \
  DBMATE_MIGRATIONS_DIR="$PWD/db/migrations" DBMATE_MIGRATIONS_TABLE=dbmate.schema_migrations \
  DBMATE_NO_DUMP_SCHEMA=true npx --yes dbmate@2.37.0 --wait up >/dev/null
psql -X -q -v ON_ERROR_STOP=1 -d vv_test -f db/tests/000_helpers.test.sql >/dev/null

if [ "$SETOR" = e2e ]; then
  DATABASE_URL_TEST="postgres://vv_api:$VV_API_PASSWORD@$PGHOST:$PGPORT/vv_test" \
  DATABASE_URL_ADMIN_TEST="postgres://postgres:$PGPASSWORD@$PGHOST:$PGPORT/vv_test" \
    npm run test:e2e --prefix apps/api
else
  cd apps/worker
  VV_DATABASE_URL_TEST="postgresql://vv_worker:$VV_WORKER_PASSWORD@$PGHOST:$PGPORT/vv_test" \
  VV_ADMIN_URL_TEST="postgresql://postgres:$PGPASSWORD@$PGHOST:$PGPORT/vv_test" \
    uv run pytest -q --tb=short
fi
