#!/usr/bin/env python3
"""Generate user configs (0600) for VM users (coord|exec) or host Mac (--host-mac):
  VM mode (coord|exec):
    1) ~/.gemini/antigravity-cli/settings.json (toolPermission=always-proceed)
    2) ~/.claude/settings.json (extended standard utilities + deny rules)
    3) ~/.grok/config.toml
    4) ~/.codex/config.toml
  Host Mac mode (--host-mac):
    1) ~/.gemini/antigravity-cli/settings.json (toolPermission=request-review + DOMAINS)
"""
import datetime
import json
import os
import re
import shutil
import sys
try:
    import tomllib
except ImportError:
    tomllib = None

DOMAINS = [
    "brew.sh",
    "ghcr.io",
    "pkg-containers.githubusercontent.com",
    "docs.oracle.com",
    "docs.spring.io",
    "docs.hibernate.org",
    "docs.jboss.org",
    "jakarta.ee",
    "www.postgresql.org",
    "jdbc.postgresql.org",
    "www.rabbitmq.com",
    "rabbitmq.github.io",
    "javadoc.io",
    "jspecify.dev",
    "tomcat.apache.org",
    "www.slf4j.org",
    "logback.qos.ch",
    "docs.micrometer.io",
    "docs.junit.org",
    "assertj.github.io",
    "site.mockito.org",
    "java.testcontainers.org",
    "cucumber.io",
    "docs.gradle.org",
    "plugins.gradle.org",
    "services.gradle.org",
    "downloads.gradle.org",
    "plugins-artifacts.gradle.org",
    "pitest.org",
    "gradle-pitest-plugin.solidsoft.info",
    "www.archunit.org",
    "checkstyle.org",
    "docs.pmd-code.org",
    "www.jacoco.org",
    "code.claude.com",
    "raw.githubusercontent.com",
    "objects.githubusercontent.com",
    "repo.maven.apache.org",
    "hub.docker.com",
    "registry-1.docker.io",
    "auth.docker.io",
    "production.cloudflare.docker.com",
    "mirror.gcr.io",
    "docs.liquibase.com",
    "prometheus.io",
    "docs.docker.com",
    "git-scm.com",
    "docs.github.com",
    "kubernetes.io",
    "search.maven.org",
    "central.sonatype.com",
    "api.osv.dev",
    "adoptium.net",
    "clickhouse.com",
    "openjdk.org",
    "playwright.dev",
    "playwright.azureedge.net",
    "microsoft.com",
    "react.dev",
    "vite.dev",
    "vitest.dev",
    "www.typescriptlang.org",
    "eslint.org",
    "typescript-eslint.io",
    "stryker-mutator.io",
    "testing-library.com",
    "mswjs.io",
    "jscpd.dev",
    "docs.npmjs.com",
    "registry.npmjs.org",
    "wiremock.org",
    "developer.mozilla.org",
    "html.spec.whatwg.org",
    "www.w3.org",
    "w3c.github.io",
    "webkit.org",
    "developer.hashicorp.com",
    "openbao.org",
    "docs.k3s.io",
    "katacontainers.io",
    "learn.chatgpt.com",
    "developers.openai.com",
    "www.rfc-editor.org",
    "notifications.spec.whatwg.org",
    "docs.x.ai",
    "antigravity.google",
]

AGY_COMMON_COMMANDS = [
    "command(./gradlew)",
    "command(gradle)",
    "command(mvn)",
    "command(npm)",
    "command(npx)",
    "command(pnpm)",
    "command(yarn)",
    "command(git)",
    "command(gh pr create)",
    "command(gh pr view)",
    "command(gh pr checks)",
    "command(gh pr comment)",
    "command(javap)",
    "command(rg)",
    "command(grep)",
    "command(ls)",
    "command(wc)",
    "command(timeout 3600 grok -p)",
    "command(grok -p)",
    "command(grok -r)",
    "command(timeout 3600 codex exec --sandbox read-only)",
    "command(codex exec --sandbox read-only)",
    "command(jq)",
    "command(python3 -I gauntlet/hooks/report_check.py)",
    "command(python3 -I gauntlet/tools/report_check.py)",
    "command(python3 -B gauntlet/tools/report_check.py)",
    "command(python3 -I -B gauntlet/tools/report_check.py)",
    "command(python3 gauntlet/tools/report_check.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/report_check.py\")",
    "command(python3 gauntlet/hooks/stop_gate.py)",
    "command(python3 -B gauntlet/hooks/stop_gate.py)",
    "command(python3 -I -B gauntlet/hooks/stop_gate.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/hooks/stop_gate.py\")",
    "command(python3 gauntlet/tools/prose_check.py)",
    "command(python3 -B gauntlet/tools/prose_check.py)",
    "command(python3 -I -B gauntlet/tools/prose_check.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/prose_check.py\")",
    "command(python3 gauntlet/tools/symbol_map.py)",
    "command(python3 -B gauntlet/tools/symbol_map.py)",
    "command(python3 -I -B gauntlet/tools/symbol_map.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/symbol_map.py\")",
    "command(python3 gauntlet/tools/docs_registry.py)",
    "command(python3 -B gauntlet/tools/docs_registry.py)",
    "command(python3 -I -B gauntlet/tools/docs_registry.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/docs_registry.py\")",
    "command(python3 gauntlet/tools/turbo.py)",
    "command(python3 -B gauntlet/tools/turbo.py)",
    "command(python3 -I -B gauntlet/tools/turbo.py)",
    "command(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/turbo.py\")",
    "command(GROK_SANDBOX=read-only timeout 3600 grok -p -)",
    "command(GROK_SANDBOX=read-only grok -r)",
]

AGY_COORD_EXTRA_ALLOW = [
    "command(agy -p)",
    "command(python3 -I gauntlet/adapters/antigravity/agy_hooks.py)",
    "command(env -u GAUNTLET_GUARD python3 -I gauntlet/adapters/antigravity/agy_hooks.py)",
    "command(python3 -I gauntlet/adapters/antigravity/agy_card_check.py)",
    "command(/usr/local/bin/agy-card-check)",
]

CLAUDE_COMMON_COMMANDS = [
    "Bash(./gradlew *)",
    "Bash(./gradlew:*)",
    "Bash(awk *)",
    "Bash(cat *)",
    "Bash(codex exec --sandbox read-only *)",
    "Bash(codex exec --sandbox read-only:*)",
    "Bash(date *)",
    "Bash(diff *)",
    "Bash(docker *)",
    "Bash(find *)",
    "Bash(gh pr checks *)",
    "Bash(gh pr checks:*)",
    "Bash(gh pr comment *)",
    "Bash(gh pr comment:*)",
    "Bash(gh pr create *)",
    "Bash(gh pr create:*)",
    "Bash(gh pr diff *)",
    "Bash(gh pr view *)",
    "Bash(gh pr view:*)",
    "Bash(gh run list *)",
    "Bash(gh run view *)",
    "Bash(git *)",
    "Bash(git:*)",
    "Bash(gradle:*)",
    "Bash(grep *)",
    "Bash(grep:*)",
    "Bash(grok *)",
    "Bash(grok -p:*)",
    "Bash(grok -r:*)",
    "Bash(GROK_SANDBOX=read-only timeout 3600 grok -p -:*)",
    "Bash(GROK_SANDBOX=read-only grok -r:*)",
    "Bash(head *)",
    "Bash(java *)",
    "Bash(javac *)",
    "Bash(javap *)",
    "Bash(javap:*)",
    "Bash(jq *)",
    "Bash(jq:*)",
    "Bash(ls *)",
    "Bash(ls:*)",
    "Bash(mvn:*)",
    "Bash(npm:*)",
    "Bash(npx:*)",
    "Bash(pdftoppm *)",
    "Bash(pdftotext *)",
    "Bash(pnpm:*)",
    "Bash(printenv *)",
    "Bash(python3 *)",
    "Bash(python3 -I gauntlet/hooks/report_check.py:*)",
    "Bash(python3 -I gauntlet/tools/report_check.py:*)",
    "Bash(python3 -B gauntlet/tools/report_check.py:*)",
    "Bash(python3 -I -B gauntlet/tools/report_check.py:*)",
    "Bash(python3 gauntlet/tools/report_check.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/report_check.py\":*)",
    "Bash(python3 gauntlet/hooks/stop_gate.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/hooks/stop_gate.py\":*)",
    "Bash(python3 gauntlet/tools/prose_check.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/prose_check.py\":*)",
    "Bash(python3 gauntlet/tools/symbol_map.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/symbol_map.py\":*)",
    "Bash(python3 gauntlet/tools/docs_registry.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/docs_registry.py\":*)",
    "Bash(python3 gauntlet/tools/turbo.py:*)",
    "Bash(python3 -B gauntlet/tools/turbo.py:*)",
    "Bash(python3 -I -B gauntlet/tools/turbo.py:*)",
    "Bash(python3 -B \"$(git rev-parse --show-toplevel)/gauntlet/tools/turbo.py\":*)",
    "Bash(rg *)",
    "Bash(rg:*)",
    "Bash(sed *)",
    "Bash(sort *)",
    "Bash(tail *)",
    "Bash(timeout *)",
    "Bash(timeout 3600 codex exec --sandbox read-only:*)",
    "Bash(timeout 3600 grok -p:*)",
    "Bash(wc *)",
    "Bash(wc:*)",
    "Bash(yarn:*)",
]

CLAUDE_COORD_EXTRA_ALLOW = [
    "Bash(agy -p:*)",
    "Bash(python3 -I gauntlet/adapters/antigravity/agy_hooks.py:*)",
    "Bash(env -u GAUNTLET_GUARD python3 -I gauntlet/adapters/antigravity/agy_hooks.py:*)",
    "Bash(python3 -I gauntlet/adapters/antigravity/agy_card_check.py:*)",
    "Bash(/usr/local/bin/agy-card-check:*)",
]

DENY_GIT_GH_CMDS = [
    "gh pr merge",
    "gh workflow disable",
    "git rebase",
    "git filter-branch",
    "git filter-repo",
    "git update-ref",
    "git replace",
    "git revert",
    "git commit --amend",
    "git reset --hard",
    "git push --force",
    "git push -f",
    "git push --force-with-lease",
    "git push --mirror",
    "git push --all",
    "git push --delete",
    "git push -d",
    "git checkout -B",
    "git switch -C",
    "git branch -f",
    "git branch -D",
    "git branch -M",
    "git commit --am",
    "git push --m",
    "git push --al",
    "git push --b",
    "git push --del",
    "git branch --forc",
    "git branch --d",
    "git branch --mo",
    "git branch --cop",
    "git switch --force-",
]


def write_json_0600(path: str, data: dict) -> None:
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def load_json_if_exists(path: str) -> dict:
    if os.path.exists(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                raw = f.read().strip()
                if raw:
                    return json.loads(raw)
        except Exception:
            return {}
    return {}


AGY_REPO_DENY_SUFFIXES = [
    "gauntlet/",
    ".claude/",
    ".agents/",
    ".gemini/",
    ".grok/",
    ".codex/",
    ".qwen/",
    ".kimi-code/",
    "CLAUDE.md",
    "GEMINI.md",
    "QWEN.md",
    "AGENTS.md",
    "AGENTS.override.md",
    ".qwenignore",
    ".agentignore",
    ".aiignore",
    ".mcp.json",
    ".github/workflows/gauntlet.yml",
    ".github/workflows/gauntlet-kit.yml",
    ".github/workflows/gauntlet-weekly.yml",
    ".github/workflows/worker-patch.yml",
    ".gitlab-ci.yml",
    "CODEOWNERS",
    ".github/CODEOWNERS",
    ".gitlab/CODEOWNERS",
    ".git/",
]
NON_PATH_ACTIONS = frozenset({"command", "mcp", "read_url"})
PERMISSION_RULE_RE = re.compile(r"^([a-z_]+)\((.*)\)$", re.S)


def discover_git_worktrees(projects_root: str) -> list[str]:
    roots: list[str] = []
    if not os.path.isdir(projects_root):
        return roots
    for repo in sorted(os.listdir(projects_root)):
        if repo.startswith("."):
            continue
        repo_dir = os.path.join(projects_root, repo)
        if not os.path.isdir(repo_dir):
            continue
        for sub in sorted(os.listdir(repo_dir)):
            if sub.startswith("."):
                continue
            sub_path = os.path.join(repo_dir, sub)
            if not os.path.isdir(sub_path):
                continue
            if os.path.exists(os.path.join(sub_path, ".git")):
                roots.append(os.path.realpath(sub_path))
            elif sub == "steps":
                for nested in sorted(os.listdir(sub_path)):
                    nested_path = os.path.join(sub_path, nested)
                    if not nested.startswith(".") and os.path.isdir(nested_path) and os.path.exists(os.path.join(nested_path, ".git")):
                        roots.append(os.path.realpath(nested_path))
    return sorted(set(roots))


def build_agy_deny(home: str, projects_root: str) -> list[str]:
    rules: list[str] = []
    for wt in discover_git_worktrees(projects_root):
        wt_clean = wt.rstrip(os.sep) or os.sep
        for sfx in AGY_REPO_DENY_SUFFIXES:
            rules.append(f"write_file({wt_clean}/{sfx})")
    rules.extend([
        f"write_file({home}/.gemini/)",
        f"write_file({home}/.agents/)",
        f"write_file({home}/.claude/)",
        f"write_file({home}/.grok/)",
        f"write_file({home}/.codex/)",
        f"write_file({home}/.qwen/)",
        f"write_file({home}/.kimi-code/)",
        f"write_file({home}/.config/gauntlet/)",
        f"write_file({home}/.gradle/gradle.properties)",
        f"write_file({home}/.gradle/init.gradle)",
        f"write_file({home}/.gradle/init.gradle.kts)",
        f"write_file({home}/.gradle/init.d/)",
        f"write_file({home}/.env)",
    ])
    rules.extend(f"command({c})" for c in DENY_GIT_GH_CMDS)
    return rules


def build_claude_deny(home: str) -> list[str]:
    protected_globs = [
        "gauntlet/**",
        ".claude/**",
        ".agents/**",
        ".gemini/**",
        ".grok/**",
        ".codex/**",
        ".qwen/**",
        ".kimi-code/**",
        "CLAUDE.md",
        "GEMINI.md",
        "QWEN.md",
        "AGENTS.md",
        "AGENTS.override.md",
        ".qwenignore",
        ".agentignore",
        ".aiignore",
        ".mcp.json",
        ".github/workflows/gauntlet.yml",
        ".github/workflows/gauntlet-kit.yml",
        "CODEOWNERS",
        ".github/CODEOWNERS",
        ".gitlab/CODEOWNERS",
        "~/.claude/**",
        "~/.gemini/**",
        "~/.agents/**",
        "~/.grok/**",
        "~/.codex/**",
        "~/.qwen/**",
        "~/.kimi-code/**",
        "~/.config/gauntlet/**",
        "~/.gradle/gradle.properties",
        "~/.gradle/init.gradle",
        "~/.gradle/init.gradle.kts",
        "~/.gradle/init.d/**",
        f"{home}/.claude/**",
        f"{home}/.gemini/**",
        f"{home}/.agents/**",
        f"{home}/.grok/**",
        f"{home}/.codex/**",
        f"{home}/.qwen/**",
        f"{home}/.kimi-code/**",
        f"{home}/.config/gauntlet/**",
        f"{home}/.gradle/gradle.properties",
        f"{home}/.gradle/init.gradle",
        f"{home}/.gradle/init.gradle.kts",
        f"{home}/.gradle/init.d/**",
    ]
    rules: list[str] = []
    seen: set[str] = set()
    for g in protected_globs:
        # Claude Code 2.1.332+: Edit(path) covers all write tools; Write(path) emits startup warnings
        rule = f"Edit({g})"
        if rule not in seen:
            seen.add(rule)
            rules.append(rule)
    for c in DENY_GIT_GH_CMDS:
        rule = f"Bash({c}:*)"
        if rule not in seen:
            seen.add(rule)
            rules.append(rule)
    return rules


def ensure_grok_config(home: str) -> str:
    grok_dir = os.path.join(home, ".grok")
    os.makedirs(grok_dir, mode=0o700, exist_ok=True)
    os.chmod(grok_dir, 0o700)
    cfg_path = os.path.join(grok_dir, "config.toml")
    existing_text = ""
    if os.path.exists(cfg_path):
        with open(cfg_path, "r", encoding="utf-8") as f:
            existing_text = f.read()

    # Desired keys per TOML table (additive merge; never sets max_timeout_secs)
    desired = [
        ("compat.claude", [("hooks", "false")]),
        ("subagents", [("max_depth", "1")]),
        ("features", [("subagent_model_inheritance", "true")]),
        ("models", [("default", '"grok-4.7"'), ("default_reasoning_effort", '"high"')]),
        ("toolset.bash", [("timeout_secs", "1800")]),
    ]

    preamble: list[str] = []
    blocks: list[tuple[str, list[str]]] = []
    cur_hdr = None
    cur_lines: list[str] = []
    for line in existing_text.splitlines(keepends=True):
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            if cur_hdr is not None:
                blocks.append((cur_hdr, cur_lines))
            cur_hdr = s
            cur_lines = [line]
        elif cur_hdr is None:
            preamble.append(line)
        else:
            cur_lines.append(line)
    if cur_hdr is not None:
        blocks.append((cur_hdr, cur_lines))

    for table, kvs in desired:
        hdr = f"[{table}]"
        idx = next((i for i, (h, _) in enumerate(blocks) if h == hdr), None)
        if idx is None:
            blines = [f"{hdr}\n"] + [f"{k} = {v}\n" for k, v in kvs]
            blocks.append((hdr, blines))
        else:
            body = "".join(blocks[idx][1])
            for k, v in kvs:
                key_re = re.compile(rf"(?m)^(\s*{re.escape(k)}\s*=\s*).*$")
                if key_re.search(body):
                    body = key_re.sub(lambda m, val=v: m.group(1) + val, body, count=1)
                else:
                    if not body.endswith("\n"):
                        body += "\n"
                    body += f"{k} = {v}\n"
            blocks[idx] = (hdr, [body])

    parts: list[str] = []
    pre_text = "".join(preamble).rstrip()
    if pre_text:
        parts.append(pre_text)
    for _, blines in blocks:
        btext = "".join(blines).strip()
        if btext:
            parts.append(btext)
    new_text = "\n\n".join(parts) + "\n"
    if tomllib is not None:
        tomllib.loads(new_text)

    tmp = f"{cfg_path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(new_text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, cfg_path)
    return cfg_path


def ensure_codex_config(home: str) -> str:
    codex_dir = os.path.join(home, ".codex")
    os.makedirs(codex_dir, mode=0o700, exist_ok=True)
    os.chmod(codex_dir, 0o700)
    cfg_path = os.path.join(codex_dir, "config.toml")
    if not os.path.exists(cfg_path) or os.path.getsize(cfg_path) == 0:
        header = (
            "# User-level Codex CLI config (managed by agy-setup / agy-trust).\n"
            "# IMPORTANT: Do NOT set sandbox_mode or [sandbox_workspace_write] here;\n"
            '# in Codex 0.172+ that disables the project\'s default_permissions = "gauntlet" profile.\n'
            "# Only exact working directories (coordinator, main, step-*) are trusted below so\n"
            "# temporary worktrees for external read-only subagent cards do NOT inherit trust.\n"
        )
        tmp = f"{cfg_path}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(header)
        os.chmod(tmp, 0o600)
        os.replace(tmp, cfg_path)
    else:
        os.chmod(cfg_path, 0o600)
    return cfg_path


def configure_host_mac(home: str) -> None:
    """Configure ~/.gemini/antigravity-cli/settings.json on the host Mac."""
    agy_path = os.path.join(home, ".gemini", "antigravity-cli", "settings.json")
    agy_existing = load_json_if_exists(agy_path)
    existed = os.path.exists(agy_path)

    existing_perms = agy_existing.get("permissions", {})
    allow: list[str] = list(existing_perms.get("allow", []))
    for d in DOMAINS:
        rule = f"read_url({d})"
        if rule not in allow:
            allow.append(rule)
    deny: list[str] = []
    for raw_rule in existing_perms.get("deny", []):
        if not isinstance(raw_rule, str):
            continue
        m = PERMISSION_RULE_RE.match(raw_rule)
        if not m:
            continue
        act, tgt = m.group(1), m.group(2)
        if act in NON_PATH_ACTIONS or (tgt and os.path.isabs(tgt) and not tgt.startswith("~") and "<" not in tgt and ">" not in tgt):
            if raw_rule not in deny:
                deny.append(raw_rule)

    agy_cfg = dict(agy_existing)
    agy_cfg["$schema"] = "https://antigravity.google/schemas/v1/settings.json"
    agy_cfg["toolPermission"] = "request-review"
    agy_cfg["permissions"] = {"allow": allow, "deny": deny}

    backup_path = None
    if existed and agy_cfg != agy_existing:
        base_bak = f"{agy_path}.bak"
        if not os.path.exists(base_bak):
            backup_path = base_bak
        else:
            ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
            backup_path = f"{agy_path}.bak.{ts}"
        shutil.copy2(agy_path, backup_path)
        os.chmod(backup_path, 0o600)

    write_json_0600(agy_path, agy_cfg)
    bak_msg = f", backup={backup_path}" if backup_path else ""
    print(
        f"[host-mac] Updated {agy_path} "
        f"(toolPermission=request-review, allow={len(allow)}, deny={len(deny)}{bak_msg})"
    )


def main() -> None:
    if len(sys.argv) != 2 or sys.argv[1] not in ("coord", "exec", "--host-mac"):
        sys.exit("Usage: generate-settings.py <coord|exec|--host-mac>")

    mode = sys.argv[1]
    home = os.path.expanduser("~")
    assert len(DOMAINS) == 86, f"Expected 86 domains, got {len(DOMAINS)}"

    if mode == "--host-mac":
        configure_host_mac(home)
        return

    role = mode
    projects_root = os.path.join(home, "projects")
    os.makedirs(projects_root, mode=0o755, exist_ok=True)

    # 1. Antigravity settings.json (VM contour: always-proceed + strictly absolute deny list)
    agy_path = os.path.join(home, ".gemini", "antigravity-cli", "settings.json")
    agy_existing = load_json_if_exists(agy_path)

    read_urls = [f"read_url({d})" for d in DOMAINS]
    agy_allow = list(AGY_COMMON_COMMANDS) + read_urls
    if role == "coord":
        agy_allow.extend(AGY_COORD_EXTRA_ALLOW)
        for entry in sorted(os.listdir(projects_root)):
            if not entry.startswith(".") and os.path.isdir(os.path.join(projects_root, entry)):
                plan_rule = f"write_file({home}/projects/{entry}/plan/)"
                if plan_rule not in agy_allow:
                    agy_allow.append(plan_rule)
        for prev in agy_existing.get("permissions", {}).get("allow", []):
            if prev.startswith(f"write_file({home}/projects/") and prev.endswith("/plan/)") and prev not in agy_allow:
                agy_allow.append(prev)

    agy_deny = build_agy_deny(home, projects_root)
    trusted = [w for w in agy_existing.get("trustedWorkspaces", []) if os.path.exists(w)]
    if projects_root not in trusted:
        trusted.append(projects_root)

    agy_cfg = dict(agy_existing)
    agy_cfg["$schema"] = "https://antigravity.google/schemas/v1/settings.json"
    agy_cfg["agentMode"] = "accept-edits"
    agy_cfg["toolPermission"] = "always-proceed"
    agy_cfg["enableTerminalSandbox"] = False
    agy_cfg["allowNonWorkspaceAccess"] = False
    agy_cfg["model"] = "Gemini 4 Carbon (High)" if role == "coord" else "Gemini 4 Neon (High)"
    agy_cfg.pop("orchestrator", None)
    agy_cfg["permissions"] = {"allow": agy_allow, "deny": agy_deny}
    agy_cfg["trustedWorkspaces"] = trusted
    write_json_0600(agy_path, agy_cfg)

    # 2. Claude Code ~/.claude/settings.json
    claude_dir = os.path.join(home, ".claude")
    os.makedirs(claude_dir, mode=0o700, exist_ok=True)
    os.chmod(claude_dir, 0o700)
    claude_path = os.path.join(claude_dir, "settings.json")
    claude_existing = load_json_if_exists(claude_path)

    web_fetches = [f"WebFetch(domain:{d})" for d in DOMAINS]
    claude_allow = list(CLAUDE_COMMON_COMMANDS) + web_fetches
    if role == "coord":
        claude_allow.extend(CLAUDE_COORD_EXTRA_ALLOW)
        existing_repos = [
            entry for entry in sorted(os.listdir(projects_root))
            if not entry.startswith(".") and os.path.isdir(os.path.join(projects_root, entry))
        ]
        for prefix in ("Read", "Edit"):
            r_glob = f"{prefix}({home}/projects/*/plan/**)"
            if r_glob not in claude_allow:
                claude_allow.append(r_glob)
            for repo_name in existing_repos:
                r_repo = f"{prefix}({home}/projects/{repo_name}/plan/**)"
                if r_repo not in claude_allow:
                    claude_allow.append(r_repo)
        for prev in claude_existing.get("permissions", {}).get("allow", []):
            if isinstance(prev, str) and prev.startswith("Write(") and prev.endswith(")"):
                edit_equiv = "Edit(" + prev[len("Write("):]
                if "/plan/" in edit_equiv and edit_equiv not in claude_allow:
                    claude_allow.append(edit_equiv)
                continue
            if "/plan/" in prev and prev not in claude_allow:
                claude_allow.append(prev)

    claude_deny = build_claude_deny(home)
    claude_cfg = dict(claude_existing)
    claude_env = dict(claude_existing.get("env") or {})
    claude_env.pop("GAUNTLET_GRADLE_ARGS", None)
    claude_env["DISABLE_AUTOUPDATER"] = "1"
    claude_env["BASH_DEFAULT_TIMEOUT_MS"] = "600000"
    claude_env["BASH_MAX_TIMEOUT_MS"] = "5400000"
    claude_cfg["env"] = claude_env
    claude_cfg["permissions"] = {"allow": claude_allow, "deny": claude_deny}
    write_json_0600(claude_path, claude_cfg)

    # Keep ~/.claude.json autoUpdates=false & clear stuck install_failed state (preserving auth/keys)
    claude_state_path = os.path.join(home, ".claude.json")
    if os.path.exists(claude_state_path):
        cstate = load_json_if_exists(claude_state_path)
        if cstate:
            cstate["autoUpdates"] = False
            for bad_k in ("autoUpdateStatus", "lastUpdateStatus", "installStatus"):
                if cstate.get(bad_k) == "install_failed":
                    cstate.pop(bad_k, None)
            write_json_0600(claude_state_path, cstate)
    last_upd_path = os.path.join(claude_dir, ".last-update-result.json")
    if os.path.exists(last_upd_path):
        lupd = load_json_if_exists(last_upd_path)
        if lupd.get("status") == "install_failed" or lupd.get("outcome") == "failed":
            os.remove(last_upd_path)

    # 3. Grok Build ~/.grok/config.toml
    grok_path = ensure_grok_config(home)

    # 4. OpenAI Codex ~/.codex/config.toml (no sandbox_mode; targeted trust managed by agy-trust)
    codex_path = ensure_codex_config(home)

    print(
        f"[{role}] Updated:\n"
        f"  - {agy_path} (allow={len(agy_allow)}, deny={len(agy_deny)})\n"
        f"  - {claude_path} (allow={len(claude_allow)}, deny={len(claude_deny)})\n"
        f"  - {grok_path} ([compat.claude] hooks = false)\n"
        f"  - {codex_path} (0600, targeted trust via agy-trust)"
    )


if __name__ == "__main__":
    main()
