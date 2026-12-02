#!/usr/bin/env bash
# Idempotent bootstrap script for a new Apple Silicon Mac:
#   1) Checks limactl and agy on macOS
#   2) Configures host Mac ~/.gemini/antigravity-cli/settings.json (--host-mac + .bak) & ~/.gemini/GEMINI.md
#   3) Installs persistent /Library/LaunchDaemons/com.local.tcpkeepalive.plist & applies sysctl
#   4) Installs symlink ~/vm-setup/bin/agy-vm -> ~/.local/bin/agy-vm
#   5) Creates/starts Lima VM agy-gauntlet (if absent) and runs system/image/user provisioning
#   6) Prints manual authorization and project initialization checklist
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM_NAME="${AGY_VM_NAME:-agy-gauntlet}"
VM_YAML="${AGY_VM_YAML:-${SCRIPT_DIR}/agy-gauntlet.lima.yaml}"
HOST_ONLY="false"
SKIP_KEEPALIVE="false"

for arg in "$@"; do
  case "$arg" in
    --host-only)      HOST_ONLY="true" ;;
    --skip-keepalive) SKIP_KEEPALIVE="true" ;;
    -h|--help)
      cat <<'EOF'
Usage: ./bootstrap-mac.sh [--host-only] [--skip-keepalive]

Options:
  --host-only       Configure host Mac settings, GEMINI.md, keepalive & symlink only
                    (skip creating/provisioning the Lima VM).
  --skip-keepalive  Skip installing /Library/LaunchDaemons/com.local.tcpkeepalive.plist.
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

echo "==> [1/7] Checking macOS prerequisites (limactl, agy, python3)"
if [ "$(uname -s)" != "Darwin" ]; then
  echo "WARNING: This script is designed for macOS (Apple Silicon)." >&2
elif [ "$(uname -m)" != "arm64" ]; then
  echo "WARNING: Expected Apple Silicon (arm64), detected $(uname -m). Check arch in ${VM_YAML}." >&2
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 is not found. Install Xcode Command Line Tools: xcode-select --install" >&2
  exit 1
fi

if ! command -v limactl >/dev/null 2>&1; then
  echo "ERROR: limactl is not installed." >&2
  echo "Install Lima via Homebrew first:" >&2
  echo "  brew install lima" >&2
  exit 1
fi
echo "  limactl: $(limactl --version)"

AGY_HOST_BIN="$(command -v agy 2>/dev/null || true)"
if [ -z "$AGY_HOST_BIN" ] && [ -x "$HOME/.local/bin/agy" ]; then
  AGY_HOST_BIN="$HOME/.local/bin/agy"
fi
if [ -n "$AGY_HOST_BIN" ]; then
  echo "  agy (host Mac): $("$AGY_HOST_BIN" --version 2>/dev/null || echo "$AGY_HOST_BIN")"
else
  echo "  WARNING: agy CLI is not installed on host Mac yet."
  echo "  Install on Mac (optional, VM installs its own linux-arm64 agy):"
  echo "    curl -fsSL https://antigravity.google/cli/install.sh | bash"
fi

echo ""
echo "==> [2/7] Configuring host Mac ~/.gemini/antigravity-cli/settings.json & ~/.gemini/GEMINI.md"
python3 "${SCRIPT_DIR}/scripts/generate-settings.py" --host-mac

mkdir -p "$HOME/.gemini"
chmod 0700 "$HOME/.gemini"
python3 - <<'PY'
import os, re, shutil

path = os.path.expanduser("~/.gemini/GEMINI.md")
header = "# Глобальные технические ограничения стриминга Antigravity CLI"
block = (
    f"{header}\n"
    "- Шлюз CloudCode разрывает соединение (`Model unavailable` / `unexpected EOF`), если генерация одного вызова инструмента занимает больше 60 секунд без отправки токенов.\n"
    "- НИКОГДА не передавай больше 100 строк текста за один вызов `write_file` или `edit_file` (а в IDE/SDK — `write_to_file` / `replace_file_content`).\n"
    "- При создании нового крупного файла (>100 строк) сначала создай базовый каркас до 100 строк через `write_file`, затем дописывай остальные разделы последовательными вызовами `edit_file` по 60–100 строк.\n"
    "- При вычитке или редактировании длинных файлов всегда разбивай правки на короткие вызовы `edit_file` (до 60–100 строк каждый); при ошибке `Model unavailable` разбей правку мельче (до 80 строк) и не повторяй тот же крупный вызов.\n"
)

existed = os.path.exists(path)
existing = ""
if existed:
    with open(path, "r", encoding="utf-8") as f:
        existing = f.read()

if header in existing:
    pattern = re.compile(r"(?ms)^" + re.escape(header) + r"\n.*?(?=^# |\Z)")
    new_text = pattern.sub(block, existing, count=1)
else:
    prefix = existing.rstrip() + ("\n\n" if existing.strip() else "")
    new_text = prefix + block

if not existed or new_text != existing:
    if existed and not os.path.exists(f"{path}.bak"):
        shutil.copy2(path, f"{path}.bak")
        os.chmod(f"{path}.bak", 0o600)
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(new_text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)
    print(f"  Updated: {path} (<= 100 lines per tool call rule)")
else:
    os.chmod(path, 0o600)
    print(f"  Already configured: {path}")
PY

echo ""
echo "==> [3/7] Configuring persistent macOS TCP keepalive LaunchDaemon (25s idle / 10s interval)"
if [ "$SKIP_KEEPALIVE" = "true" ]; then
  echo "  Skipped (--skip-keepalive)."
elif [ "$(uname -s)" != "Darwin" ]; then
  echo "  Skipped (non-macOS host)."
else
  PLIST_PATH="/Library/LaunchDaemons/com.local.tcpkeepalive.plist"
  PLIST_TMP="$(mktemp /tmp/com.local.tcpkeepalive.XXXXXX.plist)"
  cat <<'EOF' > "$PLIST_TMP"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.tcpkeepalive</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/sbin/sysctl</string>
    <string>-w</string>
    <string>net.inet.tcp.keepidle=25000</string>
    <string>net.inet.tcp.keepintvl=10000</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
EOF
  if [ ! -f "$PLIST_PATH" ] || ! cmp -s "$PLIST_TMP" "$PLIST_PATH"; then
    echo "  Installing ${PLIST_PATH} (requires sudo)..."
    sudo install -o root -g wheel -m 0644 "$PLIST_TMP" "$PLIST_PATH"
    sudo launchctl bootout system/com.local.tcpkeepalive 2>/dev/null || true
    sudo launchctl bootstrap system "$PLIST_PATH"
  else
    echo "  Already installed: ${PLIST_PATH}"
  fi
  rm -f "$PLIST_TMP"

  CUR_IDLE="$(sysctl -n net.inet.tcp.keepidle 2>/dev/null || echo 0)"
  CUR_INTVL="$(sysctl -n net.inet.tcp.keepintvl 2>/dev/null || echo 0)"
  if [ "$CUR_IDLE" != "25000" ] || [ "$CUR_INTVL" != "10000" ]; then
    echo "  Applying sysctl net.inet.tcp.keepidle=25000 net.inet.tcp.keepintvl=10000 (requires sudo)..."
    sudo sysctl -w net.inet.tcp.keepidle=25000 net.inet.tcp.keepintvl=10000
  else
    echo "  Active sysctl: net.inet.tcp.keepidle=${CUR_IDLE}, net.inet.tcp.keepintvl=${CUR_INTVL}"
  fi
fi

echo ""
echo "==> [4/7] Installing symlink ${SCRIPT_DIR}/bin/agy-vm -> ~/.local/bin/agy-vm"
chmod +x \
  "${SCRIPT_DIR}/bin/agy-vm" \
  "${SCRIPT_DIR}/bin/agy-vm-review" \
  "${SCRIPT_DIR}/scripts/provision-system.sh" \
  "${SCRIPT_DIR}/scripts/preload-images.sh" \
  "${SCRIPT_DIR}/scripts/setup-user.sh" \
  "${SCRIPT_DIR}/scripts/generate-settings.py"

mkdir -p "$HOME/.local/bin"
ln -sfn "${SCRIPT_DIR}/bin/agy-vm" "$HOME/.local/bin/agy-vm"
echo "  Linked: $(ls -l "$HOME/.local/bin/agy-vm")"

if [[ ":${PATH}:" != *":${HOME}/.local/bin:"* ]]; then
  echo "  NOTE: Add ~/.local/bin to PATH in ~/.zshrc:"
  echo '    export PATH="$HOME/.local/bin:$PATH"'
fi

if [ "$HOST_ONLY" = "true" ]; then
  echo ""
  echo "==> Done (--host-only mode: VM provisioning skipped)."
  exit 0
fi

echo ""
echo "==> [5/7] Ensuring Lima VM '${VM_NAME}' exists and is running"
if [ ! -f "$VM_YAML" ]; then
  echo "ERROR: VM config not found: $VM_YAML" >&2
  exit 1
fi

VM_STATUS="$(limactl list "$VM_NAME" --format '{{.Status}}' 2>/dev/null || true)"
if [ -z "$VM_STATUS" ]; then
  DOCKER_VM_STATUS="$(limactl list docker --format '{{.Status}}' 2>/dev/null || true)"
  if [ "$DOCKER_VM_STATUS" = "Running" ]; then
    echo "  Stopping background Lima instance 'docker' to free RAM..."
    limactl stop docker
  fi
  echo "  Creating and starting '${VM_NAME}' from ${VM_YAML}..."
  limactl start --tty=false --name="$VM_NAME" "$VM_YAML"
elif [ "$VM_STATUS" != "Running" ]; then
  echo "  Starting existing VM '${VM_NAME}' (current status: ${VM_STATUS})..."
  limactl start "$VM_NAME"
else
  echo "  VM '${VM_NAME}' is already running."
fi

echo ""
echo "==> [6/7] Syncing provisioning scripts to /usr/local/share/agy-setup inside '${VM_NAME}'"
COPYFILE_DISABLE=1 tar -C "${SCRIPT_DIR}/scripts" -cf - \
  provision-system.sh preload-images.sh setup-user.sh generate-settings.py \
  | limactl shell --workdir / "$VM_NAME" sudo bash -lc \
    'mkdir -p /usr/local/share/agy-setup && tar -C /usr/local/share/agy-setup -xf - && chown root:root /usr/local/share/agy-setup/* && chmod 0755 /usr/local/share/agy-setup/*'

echo ""
echo "==> [7/7] Running idempotent VM provisioning (system, Testcontainers images, users)"
limactl shell --workdir / "$VM_NAME" sudo /usr/local/share/agy-setup/provision-system.sh
limactl shell --workdir / "$VM_NAME" sudo /usr/local/share/agy-setup/preload-images.sh
limactl shell --workdir / "$VM_NAME" sudo -u agy-coord -H bash -l /usr/local/share/agy-setup/setup-user.sh coord
limactl shell --workdir / "$VM_NAME" sudo -u agy-exec -H bash -l /usr/local/share/agy-setup/setup-user.sh exec

cat <<'CHECKLIST'

========================================================================
Bootstrap complete! Manual authorization & project setup checklist:
========================================================================

1. Authorize GitHub CLI (Fine-grained PAT) + Antigravity CLI (OAuth) in both contours:
   agy-vm auth coord
   agy-vm auth exec

2. (Optional) Authorize backup engines & external read-only subagents:
   agy-vm auth claude                 # Claude Code CLI (OAuth or --console)
   agy-vm auth codex                  # OpenAI Codex CLI (--device-auth or --key)
   agy-vm auth grok                   # Grok Build CLI (grok login or --key)

3. Initialize your repositories (clones both contours, generates host.properties & warms Gradle):
   agy-vm init <owner>/<repo>         # e.g. my-org/project-a
   agy-vm init <owner>/<other-repo>   # e.g. my-org/project-b

   (Optional: set default repo in ~/.zshrc or ~/.config/agy-vm/config:
    export AGY_DEFAULT_OWNER="<owner>"
    export AGY_DEFAULT_REPO="<repo>")

4. Verify VM, CLI & TCP keepalive status:
   agy-vm status
   sysctl net.inet.tcp.keepidle net.inet.tcp.keepintvl
CHECKLIST
