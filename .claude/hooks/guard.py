#!/usr/bin/env python3
"""Hook PreToolUse do Claude Code: barra as violações mais caras das regras do AGENTS.md.

Entrada: JSON do Claude Code no stdin. Saída:
- exit 0 sem nada: libera;
- exit 2 + mensagem no stderr: bloqueia (a mensagem volta para o agente);
- JSON com permissionDecision "ask": pede confirmação humana.

Sem dependências externas: roda com o python3 do sistema.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import PurePosixPath

PROJECT_DIR = os.environ.get("CLAUDE_PROJECT_DIR", os.getcwd())

# Front (bundle público): nenhuma credencial de banco, S3 ou chave-mestra (AGENTS.md §3.11, ADR-017).
SECRET_IN_APP = re.compile(
    r"service[_-]?role|sb_secret_|vv_(worker|owner|api)\b|VV_\w*PASSWORD|POSTGRES_PASSWORD|DATABASE_URL"
    r"|S3_SECRET|SECRET_ACCESS_KEY|CHAVE_MESTRA|(?<![A-Za-z])KEK(?![A-Za-z])|TURNSTILE_SECRET|JWT_SECRET"
    r"|VAPID_PRIVATE|SMTP_PASS\w*|VITE_\w*(?:SECRET|PASSWORD|PRIVATE|TOKEN)",
    re.IGNORECASE,
)
# API: só usa vv_api (ADR-013); credenciais do worker/owner nunca entram.
SECRET_IN_API = re.compile(r"vv_(worker|owner)\b|VV_(WORKER|OWNER)_PASSWORD|POSTGRES_PASSWORD", re.IGNORECASE)
MIGRATION_DIRS = ("db/migrations/",)
FLOAT_MONEY = re.compile(r"\bfloat\s*\(|:\s*float\b|->\s*float\b")
RLS_OFF = re.compile(r"disable\s+row\s+level\s+security|using\s*\(\s*true\s*\)", re.IGNORECASE)

# Produção é o Railway: push na branch `producao` publica (CLAUDE.md, "Só com confirmação do Adriano").
GIT_PUSH = re.compile(r"\bgit\s+(?:-[Cc]\s+\S+\s+)*push\b[^;&|\n]*")
VAI_PARA_PRODUCAO = re.compile(r"\bgit\s+(?:switch|checkout)\s+(?:-\S+\s+)*producao\b")
RAILWAY = re.compile(
    r"(?:^|[;&|(\n]|\bnpx\s)\s*(?:-\S+\s+)*(?:railway|@railway/cli)\s+(?!status\b|logs?\b|whoami\b|list\b|link\b|login\b|config\s+plan\b|help\b|--)"
    r"|(?:^|[;&|(\n]|\b(?:ba|z)?sh\s)\s*\S*infra/railway/subir\.sh",
)

DESTRUCTIVE_BASH = [
    (re.compile(r"git\s+push\b.*(--force\b|--force-with-lease\b|\s-f\b)"), "git push forçado"),
    (re.compile(r"git\s+reset\s+--hard\b"), "git reset --hard"),
    (re.compile(r"git\s+clean\s+-[a-z]*f"), "git clean -f"),
    (re.compile(r"supabase\s+db\s+reset\b.*--linked"), "reset do banco REMOTO"),
    (re.compile(r"supabase\s+db\s+push\b"), "push de migrations para projeto remoto"),
    (re.compile(r"supabase\s+test\s+db\b.*--linked"), "testes (com helpers de teste) no banco REMOTO"),
    (re.compile(r"supabase\s+(projects|branches)\s+delete\b"), "exclusão de projeto/branch Supabase"),
    (re.compile(r"\bdrop\s+(database|schema)\b", re.IGNORECASE), "DROP DATABASE/SCHEMA"),
    (re.compile(r"\btruncate\b", re.IGNORECASE), "TRUNCATE"),
    (re.compile(r"rm\s+-[a-z]*r[a-z]*f?\s+(/|~|\$HOME|\.\.?/?)(\s|$)"), "rm -rf em diretório raiz"),
    (re.compile(r"(vercel|railway)\b.*(--prod\b|\bup\b|\bdeploy\b)"), "deploy manual (deve ser via pipeline)"),
    (re.compile(r"docker\s+compose\b.*\bdown\b.*(-v\b|--volumes\b)"), "docker compose down com volumes (apaga o banco)"),
    (re.compile(r"docker\s+(volume\s+(rm|prune)|system\s+prune)\b"), "remoção de volumes Docker"),
    (re.compile(r"\bdbmate\b.*\bdrop\b"), "dbmate drop (apaga o banco)"),
    (re.compile(r"compose\.prod\.yml|ssh\s+\S*(vps|prod)"), "comando em produção (deve ser via pipeline)"),
]


# Exceções do modo rápido (AGENTS.md §0): caminho alterado -> quem precisa revisar antes de encerrar.
REVIEW = [
    (re.compile(r"(^|/)(\.env[^/]*|compose[^/]*\.ya?ml|[^/]*Dockerfile[^/]*)$|^(infra|\.railway|\.github/workflows)/"
                r"|^apps/(api/src/config\.ts|worker/src/worker/settings\.py)$|^scripts/(dev-env|criar-usuario)"),
     ("revisor-seguranca",)),
    (re.compile(r"^db/(migrations|init|tests)/"), ("revisor-migration",)),
    (re.compile(r"^apps/api/src/(auth|acesso|cripto|db|documentos|ia|push|pesquisa|precos|agenda)/"
                r"|^apps/worker/src/worker/(rules|llm|connectors|pesquisa)/"
                r"|^apps/worker/src/worker/(agenda\w*|preco|cripto|chave_ia|email|push|s3|extracao|minuta_ia)\.py$"),
     ("reviewer", "revisor-seguranca")),
]


def reviewers_for(paths: list[str]) -> list[str]:
    return sorted({r for pattern, names in REVIEW for p in paths if pattern.search(p) for r in names})


def changed_paths() -> list[str]:
    # Árvore inteira, não só o índice: "git add x && git commit" ainda não preparou nada neste ponto.
    out = subprocess.run(["git", "-C", PROJECT_DIR, "status", "--porcelain", "-uall", "--no-renames"],
                         capture_output=True, text=True, check=False).stdout
    return [line[3:].strip('"') for line in out.splitlines()]


def remind(names: list[str]) -> None:
    msg = (f"[guard] Revisão obrigatória (AGENTS.md §0, exceções): o diff toca área sensível. "
           f"Antes de encerrar, rode: {', '.join(names)}. Se já rodou sobre este diff, siga.")
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "additionalContext": msg}},
                     ensure_ascii=False))


def rel(path: str) -> str:
    try:
        return str(PurePosixPath(os.path.relpath(path, PROJECT_DIR)))
    except ValueError:
        return path


def tracked_in_main(path: str) -> bool:
    """Já commitada na dev ou na main: as duas recebem migrations que outros já aplicaram."""
    return any(
        subprocess.run(
            ["git", "-C", PROJECT_DIR, "cat-file", "-e", f"{branch}:{path}"], capture_output=True, check=False
        ).returncode
        == 0
        for branch in ("dev", "origin/dev", "main")
    )


def new_text(tool_input: dict[str, object]) -> str:
    parts: list[str] = []
    for key in ("content", "new_string"):
        value = tool_input.get(key)
        if isinstance(value, str):
            parts.append(value)
    edits = tool_input.get("edits")
    if isinstance(edits, list):
        parts.extend(e.get("new_string", "") for e in edits if isinstance(e, dict))
    return "\n".join(parts)


def block(msg: str) -> None:
    print(f"[guard] BLOQUEADO: {msg} Veja AGENTS.md §3. Não contorne: explique ao Adriano.", file=sys.stderr)
    sys.exit(2)


def ask(msg: str) -> None:
    out = {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "ask",
            "permissionDecisionReason": f"[guard] Comando sensível: {msg}. Exige autorização explícita do Adriano.",
        }
    }
    print(json.dumps(out, ensure_ascii=False))
    sys.exit(0)


def check_file(tool_input: dict[str, object]) -> None:
    raw = tool_input.get("file_path")
    if not isinstance(raw, str):
        return
    path = rel(raw)
    name = PurePosixPath(path).name
    text = new_text(tool_input)

    if re.fullmatch(r"\.env(\..+)?", name) and not name.endswith((".example", ".sample")):
        block(f"edição de arquivo de segredos ({path}). Use o .env.example correspondente.")

    if path.startswith(("apps/web/", "packages/shared/")) and SECRET_IN_APP.search(text):
        block(f"credencial de banco/S3/chave-mestra/service role no front, que vai para o bundle público ({path}).")

    is_test = re.search(r"(\.spec\.ts|\.e2e-spec\.ts)$", path) or path.startswith("apps/api/test/")
    if path.startswith("apps/api/") and not is_test and SECRET_IN_API.search(text):
        block(f"credencial de vv_worker/vv_owner na API, que só usa vv_api ({path}).")

    if path.startswith(MIGRATION_DIRS) and path.endswith(".sql"):
        if tracked_in_main(path):
            block(f"migration já commitada na dev ou na main é imutável ({path}). Crie uma nova migration.")
        if RLS_OFF.search(text):
            block(f"desligar RLS ou policy using(true) ({path}).")

    if path.startswith("apps/worker/src/worker/rules/") and FLOAT_MONEY.search(text):
        block(f"float em rules/ ({path}). Use decimal.Decimal.")


def publica(command: str) -> bool:
    if RAILWAY.search(command):
        return True
    pushes = GIT_PUSH.findall(command)
    if not pushes:
        return False
    if any(re.search(r"\bproducao\b|\s--(?:all|mirror)\b", p) for p in pushes) or VAI_PARA_PRODUCAO.search(command):
        return True
    atual = subprocess.run(["git", "-C", PROJECT_DIR, "symbolic-ref", "--short", "-q", "HEAD"],
                           capture_output=True, text=True, check=False).stdout.strip()
    return atual == "producao"


def check_bash(tool_input: dict[str, object]) -> None:
    command = tool_input.get("command")
    if not isinstance(command, str):
        return
    for pattern, label in DESTRUCTIVE_BASH:
        if pattern.search(command):
            ask(label)
    if publica(command):
        ask("muda a PRODUÇÃO (Railway)")
    if re.search(r"\bgit\b[^;&|]*\bcommit\b", command):
        names = reviewers_for(changed_paths())
        if names:
            remind(names)


def main() -> None:
    try:
        payload = json.load(sys.stdin)
    except json.JSONDecodeError:
        sys.exit(0)
    tool = payload.get("tool_name", "")
    tool_input = payload.get("tool_input") or {}
    if tool in {"Write", "Edit", "MultiEdit"}:
        check_file(tool_input)
    elif tool == "Bash":
        check_bash(tool_input)
    sys.exit(0)


if __name__ == "__main__":
    main()
