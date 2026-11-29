#!/usr/bin/env bash
# Idempotent bootstrap script for a new Apple Silicon Mac:
#   1) Checks limactl and agy on macOS
#   2) Configures ~/.gemini/antigravity-cli/settings.json on host Mac (--host-mac, request-review + .bak)
#   3) Installs symlink ~/vm-setup/bin/agy-vm -> ~/.local/bin/agy-vm
#   4) Creates/starts Lima VM agy-gauntlet (if absent) and runs system/image/user provisioning
#   5) Prints manual authorization and project initialization checklist
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VM_NAME="${AGY_VM_NAME:-agy-gauntlet}"
VM_YAML="${AGY_VM_YAML:-${SCRIPT_DIR}/agy-gauntlet.lima.yaml}"
HOST_ONLY="false"

for arg in "$@"; do
  case "$arg" in
    --host-only) HOST_ONLY="true" ;;
    -h|--help)
      cat <<'EOF'
Usage: ./bootstrap-mac.sh [--host-only]

Options:
  --host-only   Configure host Mac settings and ~/.local/bin/agy-vm symlink only
                (skip creating/provisioning the Lima VM).
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

echo "==> [1/6] Checking macOS prerequisites (limactl, agy, python3)"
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
echo "==> [2/6] Configuring host Mac ~/.gemini/antigravity-cli/settings.json (--host-mac)"
python3 "${SCRIPT_DIR}/scripts/generate-settings.py" --host-mac

echo ""
echo "==> [3/6] Installing symlink ${SCRIPT_DIR}/bin/agy-vm -> ~/.local/bin/agy-vm"
chmod +x \
  "${SCRIPT_DIR}/bin/agy-vm" \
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
echo "==> [4/6] Ensuring Lima VM '${VM_NAME}' exists and is running"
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
echo "==> [5/6] Syncing provisioning scripts to /usr/local/share/agy-setup inside '${VM_NAME}'"
COPYFILE_DISABLE=1 tar -C "${SCRIPT_DIR}/scripts" -cf - \
  provision-system.sh preload-images.sh setup-user.sh generate-settings.py \
  | limactl shell --workdir / "$VM_NAME" sudo bash -lc \
    'mkdir -p /usr/local/share/agy-setup && tar -C /usr/local/share/agy-setup -xf - && chown root:root /usr/local/share/agy-setup/* && chmod 0755 /usr/local/share/agy-setup/*'

echo ""
echo "==> [6/6] Running idempotent VM provisioning (system, Testcontainers images, users)"
limactl shell --workdir / "$VM_NAME" sudo /usr/local/share/agy-setup/provision-system.sh
limactl shell --workdir / "$VM_NAME" sudo /usr/local/share/agy-setup/preload-images.sh
limactl shell --workdir / "$VM_NAME" sudo -iu agy-coord /usr/local/share/agy-setup/setup-user.sh coord
limactl shell --workdir / "$VM_NAME" sudo -iu agy-exec /usr/local/share/agy-setup/setup-user.sh exec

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

4. Verify VM & CLI status:
   agy-vm status

5. (Optional, recommended when using VPN) Prevent 60s idle EOF drops on macOS:
   sudo sysctl -w net.inet.tcp.keepidle=25000 net.inet.tcp.keepintvl=10000
CHECKLIST
