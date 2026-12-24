"""Testes do hook guard.py. Rodar: python3 -m unittest discover -s .claude/hooks/tests"""

import json
import os
import subprocess
import sys
import unittest
from pathlib import Path

GUARD = Path(__file__).resolve().parents[1] / "guard.py"
ROOT = GUARD.parents[2]


def run(tool: str, tool_input: dict[str, object]) -> subprocess.CompletedProcess[str]:
    payload = json.dumps({"tool_name": tool, "tool_input": tool_input})
    env = {**os.environ, "CLAUDE_PROJECT_DIR": str(ROOT)}
    return subprocess.run(
        [sys.executable, str(GUARD)], input=payload, capture_output=True, text=True, env=env, check=False
    )


def path(rel: str) -> str:
    return str(ROOT / rel)


class GuardTest(unittest.TestCase):
    def assertBlocked(self, r: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn("BLOQUEADO", r.stderr)

    def assertAsks(self, r: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(r.returncode, 0)
        self.assertEqual(json.loads(r.stdout)["hookSpecificOutput"]["permissionDecision"], "ask")

    def assertAllowed(self, r: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "")

    def test_lembrete_de_revisao_por_caminho(self) -> None:
        sys.path.insert(0, str(GUARD.parent))
        from guard import reviewers_for

        self.assertEqual(reviewers_for([".railway/railway.ts"]), ["revisor-seguranca"])
        self.assertEqual(reviewers_for(["infra/railway/subir.sh", "apps/web/Dockerfile"]), ["revisor-seguranca"])
        self.assertEqual(reviewers_for(["db/migrations/1_x.sql"]), ["revisor-migration"])
        self.assertEqual(reviewers_for(["apps/api/src/auth/auth.controller.ts"]), ["reviewer", "revisor-seguranca"])
        self.assertEqual(reviewers_for(["apps/worker/src/worker/rules/precos.py"]), ["reviewer", "revisor-seguranca"])
        self.assertEqual(reviewers_for(["apps/web/src/ui/Botao.tsx", "docs/roadmap.md"]), [])

    def test_service_role_no_front(self) -> None:
        self.assertBlocked(run("Write", {"file_path": path("apps/web/src/x.ts"), "content": "const k = SUPABASE_SERVICE_ROLE_KEY"}))
        self.assertBlocked(run("Edit", {"file_path": path("apps/web/src/x.ts"), "old_string": "a", "new_string": "sb_secret_abc"}))

    def test_credencial_no_front_bloqueada(self) -> None:
        for conteudo in (
            "const u = process.env.DATABASE_URL", "vv_worker", "VV_OWNER_PASSWORD", "S3_SECRET_KEY",
            "VV_KEK=abc", "VITE_VV_KEK", "TURNSTILE_SECRET", "VITE_API_TOKEN", "VAPID_PRIVATE_KEY",
        ):
            self.assertBlocked(run("Write", {"file_path": path("apps/web/src/x.ts"), "content": conteudo}))
        self.assertAllowed(run("Write", {"file_path": path("apps/web/src/x.ts"), "content": "import.meta.env.VITE_API_URL"}))
        self.assertAllowed(run("Write", {"file_path": path("apps/web/src/x.ts"), "content": "VITE_TURNSTILE_SITEKEY"}))

    def test_api_so_usa_vv_api(self) -> None:
        self.assertBlocked(run("Write", {"file_path": path("apps/api/src/db/x.ts"), "content": "postgres://vv_worker:x@db/vv"}))
        self.assertAllowed(run("Write", {"file_path": path("apps/api/src/db/x.ts"), "content": "DATABASE_URL vv_api"}))
        self.assertAllowed(run("Write", {"file_path": path("apps/api/src/config.spec.ts"), "content": "'vv_worker'"}))

    def test_migration_db_rls_off_e_imutavel(self) -> None:
        mig = path("db/migrations/29990101000000_x.sql")
        self.assertBlocked(run("Write", {"file_path": mig, "content": "alter table priv.x disable row level security;"}))
        self.assertAllowed(run("Write", {"file_path": mig, "content": "alter table priv.x enable row level security;"}))
        self.assertBlocked(run("Edit", {"file_path": path("db/migrations/20261103010000_fundacao.sql"), "old_string": "a", "new_string": "b"}))

    def test_migration_commitada_so_na_dev_e_imutavel(self) -> None:
        import tempfile

        with tempfile.TemporaryDirectory() as d:
            git = ["git", "-C", d, "-c", "user.name=t", "-c", "user.email=t@t"]
            subprocess.run(git + ["init", "-q", "-b", "main"], check=True)
            subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "x"], check=True)
            subprocess.run(git + ["switch", "-q", "-c", "dev"], check=True)
            mig = Path(d, "db/migrations/29990101000000_x.sql")
            mig.parent.mkdir(parents=True)
            mig.write_text("select 1;\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "y"], check=True)
            payload = json.dumps({"tool_name": "Edit", "tool_input": {"file_path": str(mig), "old_string": "1", "new_string": "2"}})
            r = subprocess.run([sys.executable, str(GUARD)], input=payload, capture_output=True, text=True,
                               env={**os.environ, "CLAUDE_PROJECT_DIR": d}, check=False)
        self.assertBlocked(r)

    def test_destrutivos_docker_pedem_confirmacao(self) -> None:
        for cmd in ("docker compose down -v", "docker volume rm vv_pgdata", "npx dbmate drop", "docker compose -f infra/compose.prod.yml up -d"):
            self.assertAsks(run("Bash", {"command": cmd}))
        self.assertAllowed(run("Bash", {"command": "docker compose up -d --build"}))

    def test_publicar_no_railway_pede_confirmacao(self) -> None:
        for cmd in (
            "git push origin main:producao", "git push origin producao", "git push origin HEAD:refs/heads/producao",
            "git fetch -q && git push -q origin main:producao", "git -C /repo push origin main:producao",
            "git push origin --all", "git push --mirror", "git switch producao && git merge --ff-only main && git push",
            "railway config apply", "railway config apply --yes", "railway variable set X=1 --service api", "railway redeploy --service web --yes",
            "npx @railway/cli config apply", "cd infra && railway down", "infra/railway/subir.sh --yes", "bash infra/railway/subir.sh",
            "npx -y @railway/cli@latest up", "env X=1 railway redeploy", "X=1 railway down", "/opt/homebrew/bin/railway config apply", "cd infra/railway && ./subir.sh",
            "bash -c 'git push origin main:producao'", "if true; then railway down; fi", "echo $(railway redeploy)", "(railway down)",
            "git --no-pager push origin main:producao", "git -c a=b --git-dir .git push origin main:producao", "git push origin \\\n main:producao",
            "git push origin 'refs/heads/*'", "git push origin :", "git push --branches origin", "git switch producao; git push origin HEAD",
            "timeout 60 git push origin main:producao", "echo main:producao | xargs git push origin", "eval railway down", "echo \"ok $(git push origin main:producao)\"",
            "x=`railway down`", "git push origin 2>&1 main:producao", "git push -o ci.skip origin main:producao", "cd /pasta/que/nao/existe && git push",
            "git push origin $B", "git push origin \"$(git branch --show-current)\"", "git push origin dev:$(echo producao)",
            "eval \"git push origin producao\"", "eval git push origin producao",
            "cd \"$PASTA\" && git push origin HEAD", "gh pr -R x/y merge 12", "gh api -X PUT repos/x/y/pulls/3/merge", "bash 'infra/railway/subir.sh",
            "gh pr merge 12 --merge", "gh api -X POST repos/x/y/merges -f base=producao -f head=main", "git push origin 'main:producao",
        ):
            with self.subTest(cmd=cmd):
                self.assertAsks(run("Bash", {"command": cmd}))
        for cmd in (
            "git push origin dev", "git push origin main", "git log origin/producao..main", "git rev-parse origin/producao; git push origin dev",
            "railway status", "railway logs --service api", "railway config plan", "cat infra/railway/subir.sh",
            "echo 'railway redeploy explicado'", "git tag -m 'push na producao pede ok' x && git push origin dev", "git stash push -m producao",
            "gh pr view 12", "gh pr create --base dev", "git push origin dev 2>&1 | tail -1 && git switch main", "npm i -g @railway/cli", "command -v railway",
            "gh api repos/x/y/pulls/3", "npx railway status", "grep -rn railway infra", "git push -u origin feat/x", "git show producao:README.md",
        ):
            with self.subTest(cmd=cmd):
                self.assertAllowed(run("Bash", {"command": cmd}))

    def test_push_sem_destino_na_branch_producao_pede_confirmacao(self) -> None:
        import tempfile

        for branch, confere in (("producao", self.assertAsks), ("dev", self.assertAllowed)):
            with self.subTest(branch=branch), tempfile.TemporaryDirectory() as d:
                subprocess.run(["git", "-C", d, "init", "-q", "-b", branch], check=True)
                payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": "git push"}})
                confere(subprocess.run([sys.executable, str(GUARD)], input=payload, capture_output=True, text=True,
                                       env={**os.environ, "CLAUDE_PROJECT_DIR": d}, check=False))
                # de outra pasta, chegando nela por cd ou por -C
                for cmd in (f"cd {d} && git push", f"git -C {d} push origin HEAD", f"cd {d} && git push origin 2>&1 | tail -1", f"cd {d} && git push origin +@",
                            f"cd {d} && git push -o ci.skip origin"):
                    confere(run("Bash", {"command": cmd}))

    def test_service_role_no_worker_permitido(self) -> None:
        self.assertAllowed(run("Write", {"file_path": path("apps/worker/src/worker/settings.py"), "content": "supabase_service_role_key"}))

    def test_env_real_bloqueado_example_liberado(self) -> None:
        self.assertBlocked(run("Write", {"file_path": path("apps/web/.env.local"), "content": "X=1"}))
        self.assertBlocked(run("Write", {"file_path": path(".env"), "content": "X=1"}))
        self.assertAllowed(run("Write", {"file_path": path("apps/web/.env.example"), "content": "X="}))

    def test_float_em_rules(self) -> None:
        self.assertBlocked(run("Write", {"file_path": path("apps/worker/src/worker/rules/precos.py"), "content": "def f(x: float) -> float: ..."}))
        self.assertAllowed(run("Write", {"file_path": path("apps/worker/src/worker/rules/precos.py"), "content": "from decimal import Decimal"}))

    def test_rls_off_em_migration(self) -> None:
        mig = path("db/migrations/29990101000000_x.sql")
        self.assertBlocked(run("Write", {"file_path": mig, "content": "alter table priv.x disable row level security;"}))
        self.assertBlocked(run("Write", {"file_path": mig, "content": "create policy p on priv.x using ( true );"}))
        self.assertAllowed(run("Write", {"file_path": mig, "content": "alter table priv.x enable row level security;"}))

    def test_bash_destrutivo_pede_confirmacao(self) -> None:
        for cmd in [
            "git push --force origin main",
            "git push -f",
            "npx supabase db reset --linked",
            "npx supabase db push",
            "npx supabase test db --linked",
            "psql -c 'drop schema priv cascade'",
            "rm -rf /",
            "rm -rf .",
            "railway up",
            "vercel deploy --prod",
            "git reset --hard HEAD~1",
        ]:
            with self.subTest(cmd=cmd):
                self.assertAsks(run("Bash", {"command": cmd}))

    def test_bash_comum_liberado(self) -> None:
        for cmd in ["npx supabase db reset", "npx supabase test db", "rm -rf ./node_modules", "git push origin feat/x", "railway logs", "uv run pytest"]:
            with self.subTest(cmd=cmd):
                self.assertAllowed(run("Bash", {"command": cmd}))


if __name__ == "__main__":
    unittest.main()
