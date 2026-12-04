#!/usr/bin/env bash
# Per-user setup script run inside VM as agy-coord or agy-exec
set -euo pipefail

ROLE="${1:?Usage: setup-user.sh <coord|exec>}"
USER_NAME="$(id -un)"
UID_NUM="$(id -u)"

JAVA_21_HOME="/usr/lib/jvm/java-21-openjdk-arm64"
if [ ! -d "$JAVA_21_HOME" ]; then
  JAVA_21_HOME="$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")"
fi

echo "==> [${USER_NAME}] Writing ~/.agy_env and shell startup profiles"
cat <<EOF > "$HOME/.agy_env"
# Antigravity + Gauntlet environment (${USER_NAME})
export PATH="\$HOME/.local/bin:\$PATH"
export JAVA_HOME="${JAVA_21_HOME}"
export GAUNTLET_GATE_JAVA_HOME="${JAVA_21_HOME}"
export ORG_GRADLE_PROJECT_publicRepositories=true
unset GAUNTLET_GRADLE_ARGS
export GIT_PAGER=cat
export LESS="-FRX"
export AGY_CLI_AUTO_COMPACT_OVERRIDE="80%"
export AGY_CLI_DISABLE_AUTO_UPDATE=true
export DISABLE_AUTOUPDATER=1
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0
export XDG_RUNTIME_DIR="/run/user/\$(id -u)"
export DBUS_SESSION_BUS_ADDRESS="unix:path=\${XDG_RUNTIME_DIR}/bus"
if [ -x /usr/local/bin/agy-unlock-keyring ]; then
  /usr/local/bin/agy-unlock-keyring || true
fi
if [ -z "\${XAI_API_KEY:-}" ] && [ -S "\${XDG_RUNTIME_DIR}/bus" ] && command -v secret-tool >/dev/null 2>&1; then
  _agy_xai_key="\$(secret-tool lookup service xai-grok account api_key 2>/dev/null || true)"
  if [ -n "\$_agy_xai_key" ]; then
    export XAI_API_KEY="\$_agy_xai_key"
  fi
  unset _agy_xai_key
fi
EOF

chmod 0600 "$HOME/.agy_env"

# Strip any legacy GAUNTLET_GRADLE_ARGS exports from shell startup files and live tmux environments
for rc_file in "$HOME/.bashrc" "$HOME/.profile" "$HOME/.bash_profile"; do
  if [ -f "$rc_file" ] && grep -q 'GAUNTLET_GRADLE_ARGS' "$rc_file" 2>/dev/null; then
    sed -i '/GAUNTLET_GRADLE_ARGS/d' "$rc_file"
  fi
done
if command -v tmux >/dev/null 2>&1 && tmux list-sessions >/dev/null 2>&1; then
  tmux set-environment -gu GAUNTLET_GRADLE_ARGS 2>/dev/null || true
  while IFS= read -r _ts; do
    [ -n "$_ts" ] && tmux set-environment -u -t "$_ts" GAUNTLET_GRADLE_ARGS 2>/dev/null || true
  done < <(tmux list-sessions -F '#{session_name}' 2>/dev/null || true)
fi

echo "==> [${USER_NAME}] Configuring ~/.gradle/gradle.properties (idletimeout=600000; stripping hardcoded gauntlet shard/thread keys)"
mkdir -p "$HOME/.gradle"
python3 - <<'PY'
import os, re

path = os.path.expanduser("~/.gradle/gradle.properties")
strip_re = re.compile(r"^\s*gauntlet\.(?:gherkinShards|pitThreads)\s*[=:]")
defaults = [
    ("publicRepositories", "true"),
    ("org.gradle.parallel", "true"),
    ("org.gradle.workers.max", "8"),
    ("org.gradle.vfs.watch", "true"),
    ("org.gradle.daemon.idletimeout", "600000"),
]
enforced = {"org.gradle.daemon.idletimeout": "600000"}
default_keys = {k for k, _ in defaults}

kept = []
seen = set()
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            if strip_re.match(line):
                continue
            m = re.match(r"^\s*([A-Za-z0-9_.-]+)\s*[=:]", line)
            if m:
                key = m.group(1)
                if key in enforced:
                    if key not in seen:
                        kept.append(f"{key}={enforced[key]}")
                        seen.add(key)
                    continue
                if key in default_keys:
                    seen.add(key)
            kept.append(line.rstrip("\n"))

for k, v in defaults:
    if k not in seen:
        kept.append(f"{k}={v}")

tmp = f"{path}.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    f.write("\n".join(kept).rstrip("\n") + "\n")
os.chmod(tmp, 0o600)
os.replace(tmp, path)
PY

echo "==> [${USER_NAME}] Ensuring ~/.config/gauntlet/host.properties (dynamic safe profile, 0600)"
mkdir -p "$HOME/.config/gauntlet"
chmod 0700 "$HOME/.config/gauntlet"
python3 - <<'PY'
import glob, os, subprocess

dst = os.path.expanduser("~/.config/gauntlet/host.properties")
home = os.path.expanduser("~")
# Prefer repo gauntlet/hooks/host_sizing.py if any project is already cloned
sizing_candidates = sorted(
    glob.glob(os.path.join(home, "projects", "*", "coordinator", "gauntlet", "hooks", "host_sizing.py"))
    + glob.glob(os.path.join(home, "projects", "*", "main", "gauntlet", "hooks", "host_sizing.py"))
)
content = None
for script in sizing_candidates:
    proj_dir = os.path.dirname(os.path.dirname(os.path.dirname(script)))
    r = subprocess.run(
        ["python3", "-I", script, "--project-dir", proj_dir, "--emit-properties", "--target-layer", "user", "--profile", "safe"],
        capture_output=True, text=True,
    )
    if r.returncode == 0 and r.stdout.strip():
        content = r.stdout.rstrip() + "\n"
        break

if content is None and not os.path.exists(dst):
    cpus = os.cpu_count() or 4
    mem_gib = 8.0
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    mem_gib = int(line.split()[1]) / (1024.0 * 1024.0)
                    break
    except OSError:
        pass
    shards = max(1, min(4, int((mem_gib - 3.5) // 3.0), max(1, cpus // 3)))
    pit_threads = max(2, min(max(2, cpus - 2), max(2, int(mem_gib // 1.3))))
    content = (
        f"# Gauntlet local host profile (safe; detected {cpus} CPU / {mem_gib:.1f} GiB)\n"
        f"gherkin.shards={shards}\n"
        f"pit.threads={pit_threads}\n"
    )

if content is not None:
    tmp = f"{dst}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(content)
    os.chmod(tmp, 0o600)
    os.replace(tmp, dst)
elif os.path.exists(dst):
    os.chmod(dst, 0o600)
PY

# Install agy FIRST so if its installer creates ~/.bash_profile, we hook ~/.bash_profile too!
mkdir -p "$HOME/projects" "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"

echo "==> [${USER_NAME}] Installing native linux-arm64 Antigravity CLI (agy) & Claude Code CLI (claude)"
if [ ! -x "$HOME/.local/bin/agy" ]; then
  curl -fsSL https://antigravity.google/cli/install.sh | bash
fi
if [ ! -x "$HOME/.local/bin/claude" ]; then
  curl -fsSL https://claude.ai/install.sh | bash
fi
echo "[${USER_NAME}] agy: $("$HOME/.local/bin/agy" --version) | claude: $("$HOME/.local/bin/claude" --version) | codex: $(command -v codex >/dev/null 2>&1 && codex --version || echo not-installed)"

# Ensure ~/.profile sources ~/.agy_env and unlocks headless keyring
if ! grep -q '\.agy_env' "$HOME/.profile" 2>/dev/null; then
  cat <<'EOF' >> "$HOME/.profile"

# Antigravity environment & headless keyring
if [ -f "$HOME/.agy_env" ]; then
  . "$HOME/.agy_env"
fi
if [ -x /usr/local/bin/agy-unlock-keyring ]; then
  /usr/local/bin/agy-unlock-keyring || true
fi
EOF
fi

# Crucial: if ~/.bash_profile exists (e.g. created by agy install.sh), bash -l ignores ~/.profile unless ~/.bash_profile sources it!
if [ -f "$HOME/.bash_profile" ] && ! grep -q '\.profile' "$HOME/.bash_profile" 2>/dev/null; then
  cat <<'EOF' >> "$HOME/.bash_profile"

if [ -f "$HOME/.profile" ]; then
  . "$HOME/.profile"
fi
EOF
fi

# Ensure ~/.bashrc ALSO loads ~/.agy_env at the VERY TOP (even for non-interactive shells)
if [ -f "$HOME/.bashrc" ] && ! grep -q '\.agy_env' "$HOME/.bashrc"; then
  TMP_BASHRC="$HOME/.bashrc.agy.tmp"
  cat <<'EOF' > "$TMP_BASHRC"
# Antigravity environment & headless keyring (loaded before interactive guard)
if [ -f "$HOME/.agy_env" ]; then
  . "$HOME/.agy_env"
fi
if [ -x /usr/local/bin/agy-unlock-keyring ]; then
  /usr/local/bin/agy-unlock-keyring || true
fi

EOF
  cat "$HOME/.bashrc" >> "$TMP_BASHRC"
  mv "$TMP_BASHRC" "$HOME/.bashrc"
fi

# Ensure ~/.tmux.conf keeps useful defaults
cat <<'EOF' > "$HOME/.tmux.conf"
set -g default-terminal "tmux-256color"
set -g history-limit 50000
set -g mouse on
set -s escape-time 10
set -g update-environment "DISPLAY SSH_ASKPASS SSH_AUTH_SOCK SSH_AGENT_PID SSH_CONNECTION WINDOWID XAUTHORITY XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS AGY_CLI_AUTO_COMPACT_OVERRIDE"
EOF

# Load environment now
. "$HOME/.agy_env"
/usr/local/bin/agy-unlock-keyring

echo "==> [${USER_NAME}] Generating user configs (~/.gemini, ~/.claude, ~/.grok, ~/.codex)"
mkdir -p "$HOME/.codex" "$HOME/.gemini"
chmod 0700 "$HOME/.codex" "$HOME/.gemini"
python3 /usr/local/share/agy-setup/generate-settings.py "$ROLE"

# Global chunked-write rule for Antigravity CLI (~/.gemini/GEMINI.md): <= 60 lines and 6 KB per tool call.
# Dropouts come from the network path, not from the model: see COMMANDS.md, the Model unavailable section.
python3 - <<'PY'
import os, re

path = os.path.expanduser("~/.gemini/GEMINI.md")
header = "# Глобальные технические ограничения стриминга Antigravity CLI"
block = (
    f"{header}\n"
    "- Пока модель думает над ответом или готовит один вызов инструмента, поток к ней молчит. Прокси и VPN на пути закрывают молчащие соединения, некоторые — уже через 30–60 секунд; agy показывает это как `Model unavailable` / `unexpected EOF` и повторяет запрос с начала.\n"
    "- Один вызов `write_file` или `edit_file` (в IDE/SDK — `write_to_file` / `replace_file_content`) — не больше 60 строк и 6 КБ текста. Русский Markdown с таблицами упирается в 6 КБ примерно на 30–40 строках.\n"
    "- Крупный файл: сначала каркас в тех же пределах, затем дописывай разделы следующими вызовами не больше 60 строк и 6 КБ каждый.\n"
    "- После `Model unavailable` на записи раздели её мельче — до 30 строк и 3 КБ — и не повторяй тот же вызов.\n"
)

existing = ""
if os.path.exists(path):
    with open(path, "r", encoding="utf-8") as f:
        existing = f.read()

if header in existing:
    pattern = re.compile(r"(?ms)^" + re.escape(header) + r"\n.*?(?=^# |\Z)")
    new_text = pattern.sub(block, existing, count=1)
else:
    prefix = existing.rstrip() + ("\n\n" if existing.strip() else "")
    new_text = prefix + block

if not os.path.exists(path) or new_text != existing:
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(new_text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
else:
    os.chmod(path, 0o600)
PY

# Ensure global hooks.json is NOT created so per-project .agents/hooks.json controls Gauntlet
rm -f "$HOME/.gemini/config/hooks.json" "$HOME/.gemini/antigravity-cli/hooks.json"
if [ -x /usr/local/bin/agy-trust ]; then
  /usr/local/bin/agy-trust || true
fi

if [ "$ROLE" = "exec" ]; then
  mkdir -p "$HOME/.cache/gauntlet-timings"
  chmod 0700 "$HOME/.cache/gauntlet-timings"
  python3 - <<'PY'
import glob, os, shutil

home = os.path.expanduser("~")
cache_base = os.path.join(home, ".cache", "gauntlet-timings")
projects_dir = os.path.join(home, "projects")
if os.path.isdir(projects_dir):
    for repo in sorted(os.listdir(projects_dir)):
        repo_dir = os.path.join(projects_dir, repo)
        if repo.startswith(".") or not os.path.isdir(repo_dir):
            continue
        repo_cache = os.path.join(cache_base, repo)
        os.makedirs(repo_cache, mode=0o700, exist_ok=True)
        for step_dir in sorted(glob.glob(os.path.join(repo_dir, "step-*"))):
            if not os.path.isdir(step_dir):
                continue
            cands = (
                glob.glob(os.path.join(step_dir, "build", "gauntlet", "gherkin-feature-timings.tsv"))
                + glob.glob(os.path.join(step_dir, "*", "build", "gauntlet", "gherkin-feature-timings.tsv"))
            )
            for src in cands:
                if os.path.islink(src) or not os.path.isfile(src) or os.path.getsize(src) == 0:
                    continue
                rel = os.path.relpath(src, step_dir)
                dst = os.path.join(repo_cache, rel)
                if not os.path.exists(dst) or os.path.getmtime(src) > os.path.getmtime(dst):
                    os.makedirs(os.path.dirname(dst), mode=0o700, exist_ok=True)
                    tmp = f"{dst}.tmp"
                    shutil.copy2(src, tmp)
                    os.replace(tmp, dst)
PY
fi

# Pre-enable corepack shims for user if needed
node -v >/dev/null && pnpm -v >/dev/null && yarn -v >/dev/null

chmod 0700 "$HOME"
echo "==> [${USER_NAME}] Setup complete"
