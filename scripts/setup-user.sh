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
export GAUNTLET_GRADLE_ARGS="-Pgauntlet.gherkinShards=4"
export AGY_CLI_AUTO_COMPACT_OVERRIDE="80%"
export AGY_CLI_DISABLE_AUTO_UPDATE=true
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

echo "==> [${USER_NAME}] Configuring ~/.gradle/gradle.properties"
mkdir -p "$HOME/.gradle"
cat <<'EOF' > "$HOME/.gradle/gradle.properties"
publicRepositories=true
gauntlet.gherkinShards=4
org.gradle.parallel=true
org.gradle.workers.max=8
org.gradle.vfs.watch=true
EOF
chmod 0600 "$HOME/.gradle/gradle.properties"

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
set -g update-environment "DISPLAY SSH_ASKPASS SSH_AUTH_SOCK SSH_AGENT_PID SSH_CONNECTION WINDOWID XAUTHORITY XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS"
EOF

# Load environment now
. "$HOME/.agy_env"
/usr/local/bin/agy-unlock-keyring

echo "==> [${USER_NAME}] Generating user configs (~/.gemini, ~/.claude, ~/.grok, ~/.codex)"
mkdir -p "$HOME/.codex" "$HOME/.gemini"
chmod 0700 "$HOME/.codex" "$HOME/.gemini"
python3 /usr/local/share/agy-setup/generate-settings.py "$ROLE"

# Global anti-60s streaming EOF rule for Antigravity CLI (~/.gemini/GEMINI.md)
GEMINI_MD="$HOME/.gemini/GEMINI.md"
GEMINI_RULE_MARKER="# Глобальные технические ограничения стриминга Antigravity CLI"
if [ ! -f "$GEMINI_MD" ] || ! grep -Fq "$GEMINI_RULE_MARKER" "$GEMINI_MD" 2>/dev/null; then
  [ -s "$GEMINI_MD" ] && printf '\n' >> "$GEMINI_MD"
  cat <<'EOF' >> "$GEMINI_MD"
# Глобальные технические ограничения стриминга Antigravity CLI
- Шлюз CloudCode разрывает соединение (unexpected EOF), если генерация одного вызова инструмента занимает больше 60 секунд без отправки токенов.
- НИКОГДА не передавай больше 80 строк текста за один вызов write_to_file или replace_file_content.
- При создании нового крупного файла (>80 строк) сначала создай базовый каркас до 80 строк через write_to_file, затем дописывай остальные разделы последовательными вызовами replace_file_content по 60-80 строк.
- При вычитке или редактировании длинных файлов всегда разбивай правки на несколько коротких вызовов replace_file_content (до 70-80 строк каждый).
EOF
fi
chmod 0600 "$GEMINI_MD"

# Ensure global hooks.json is NOT created so per-project .agents/hooks.json controls Gauntlet
rm -f "$HOME/.gemini/config/hooks.json" "$HOME/.gemini/antigravity-cli/hooks.json"
if [ -x /usr/local/bin/agy-trust ]; then
  /usr/local/bin/agy-trust || true
fi

# Pre-enable corepack shims for user if needed
node -v >/dev/null && pnpm -v >/dev/null && yarn -v >/dev/null

chmod 0700 "$HOME"
echo "==> [${USER_NAME}] Setup complete"
