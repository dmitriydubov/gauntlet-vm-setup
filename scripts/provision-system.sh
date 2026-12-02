#!/usr/bin/env bash
# Root provisioning script for agy-gauntlet Ubuntu 24.04 ARM64 VM
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

echo "==> [1/7] Configuring sysctl (inotify, IPv6 off, TCP keepalive) and IPv4 precedence (/etc/gai.conf)"
cat <<'EOF' > /etc/sysctl.d/99-agy.conf
fs.inotify.max_user_instances = 1024
fs.inotify.max_user_watches = 524288
kernel.apparmor_restrict_unprivileged_userns = 0
EOF
cat <<'EOF' > /etc/sysctl.d/99-gauntlet.conf
net.ipv6.conf.all.disable_ipv6 = 1
net.ipv6.conf.default.disable_ipv6 = 1
net.ipv6.conf.lo.disable_ipv6 = 1
EOF
cat <<'EOF' > /etc/sysctl.d/99-keepalive.conf
net.ipv4.tcp_keepalive_time = 25
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 5
EOF
sysctl --system >/dev/null
sysctl -w net.ipv6.conf.eth0.disable_ipv6=1 >/dev/null 2>&1 || true
sysctl fs.inotify.max_user_instances fs.inotify.max_user_watches kernel.apparmor_restrict_unprivileged_userns \
  net.ipv6.conf.all.disable_ipv6 net.ipv4.tcp_keepalive_time net.ipv4.tcp_keepalive_intvl net.ipv4.tcp_keepalive_probes

if [ -f /etc/gai.conf ]; then
  sed -i -E 's/^#\s*(precedence\s+::ffff:0:0\/96\s+100)/\1/' /etc/gai.conf
fi
if ! grep -Eq '^\s*precedence\s+::ffff:0:0/96\s+100' /etc/gai.conf 2>/dev/null; then
  echo 'precedence ::ffff:0:0/96  100' >> /etc/gai.conf
fi
HN_CUR="$(hostname)"
if ! grep -q "$HN_CUR" /etc/hosts; then
  echo "127.0.1.1 ${HN_CUR}" >> /etc/hosts
fi
cat <<'DNS_PY' > /usr/local/sbin/agy-ipv4-dns
#!/usr/bin/env python3
"""Local IPv4-first DNS proxy for Lima VM over macOS TUN/VPN.
Returns instant NODATA (NOERROR, 0 answers) for AAAA (28) and HTTPS (65) queries
so dual-stack resolvers never stall for 4s on unrouted IPv6 upstream timeouts,
and forwards all other queries to the Lima gateway DNS server.
"""
import asyncio, struct, subprocess

def detect_upstream() -> str:
    try:
        out = subprocess.check_output(["ip", "-4", "route", "show", "default"], text=True)
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 3 and parts[0] == "default" and parts[1] == "via":
                return parts[2]
    except Exception:
        pass
    return "192.168.5.2"

def parse_single_qtype(pkt: bytes):
    if len(pkt) < 17 or struct.unpack("!H", pkt[4:6])[0] != 1:
        return None, 0
    idx, n = 12, len(pkt)
    while idx < n:
        ln = pkt[idx]
        if ln == 0:
            idx += 1
            break
        if (ln & 0xC0) == 0xC0:
            idx += 2
            break
        idx += 1 + ln
    if idx + 4 > n:
        return None, 0
    return struct.unpack("!H", pkt[idx:idx + 2])[0], idx + 4

def make_nodata(pkt: bytes, qend: int) -> bytes:
    txid, req_flags = struct.unpack("!HH", pkt[:4])
    return struct.pack("!HHHHHH", txid, 0x8080 | (req_flags & 0x0100), 1, 0, 0, 0) + pkt[12:qend]

class UpstreamClient(asyncio.DatagramProtocol):
    def __init__(self, fut: asyncio.Future):
        self.fut = fut
    def datagram_received(self, data: bytes, addr):
        if not self.fut.done():
            self.fut.set_result(data)
    def error_received(self, exc):
        if not self.fut.done():
            self.fut.set_exception(exc)

class LocalDNSServer(asyncio.DatagramProtocol):
    def __init__(self, upstream_host: str):
        self.upstream = (upstream_host, 53)
        self.transport = None
    def connection_made(self, transport):
        self.transport = transport
    def datagram_received(self, data: bytes, addr):
        qtype, qend = parse_single_qtype(data)
        if qtype in (28, 65):
            self.transport.sendto(make_nodata(data, qend), addr)
            return
        asyncio.create_task(self._forward(data, addr))
    async def _forward(self, data: bytes, addr):
        loop = asyncio.get_running_loop()
        fut = loop.create_future()
        tr, _ = await loop.create_datagram_endpoint(lambda: UpstreamClient(fut), remote_addr=self.upstream)
        try:
            tr.sendto(data)
            resp = await asyncio.wait_for(fut, timeout=1.5)
            self.transport.sendto(resp, addr)
        except Exception:
            if len(data) >= 12:
                txid, req_flags = struct.unpack("!HH", data[:4])
                self.transport.sendto(struct.pack("!HHHHHH", txid, 0x8082 | (req_flags & 0x0100), 0, 0, 0, 0), addr)
        finally:
            tr.close()

async def handle_tcp(reader: asyncio.StreamReader, writer: asyncio.StreamWriter, upstream_host: str):
    try:
        hdr = await asyncio.wait_for(reader.readexactly(2), timeout=2.0)
        data = await asyncio.wait_for(reader.readexactly(struct.unpack("!H", hdr)[0]), timeout=2.0)
        qtype, qend = parse_single_qtype(data)
        if qtype in (28, 65):
            resp = make_nodata(data, qend)
            writer.write(struct.pack("!H", len(resp)) + resp)
            await writer.drain()
            return
        ur, uw = await asyncio.wait_for(asyncio.open_connection(upstream_host, 53), timeout=1.5)
        try:
            uw.write(hdr + data)
            await uw.drain()
            uhdr = await asyncio.wait_for(ur.readexactly(2), timeout=1.5)
            uresp = await asyncio.wait_for(ur.readexactly(struct.unpack("!H", uhdr)[0]), timeout=1.5)
            writer.write(uhdr + uresp)
            await writer.drain()
        finally:
            uw.close()
    except Exception:
        pass
    finally:
        writer.close()

async def main():
    upstream = detect_upstream()
    loop = asyncio.get_running_loop()
    await loop.create_datagram_endpoint(lambda: LocalDNSServer(upstream), local_addr=("127.0.0.1", 53))
    srv = await asyncio.start_server(lambda r, w: handle_tcp(r, w, upstream), "127.0.0.1", 53)
    async with srv:
        await srv.serve_forever()

if __name__ == "__main__":
    asyncio.run(main())
DNS_PY
chmod 0755 /usr/local/sbin/agy-ipv4-dns

mkdir -p /etc/systemd/resolved.conf.d
cat <<'EOF' > /etc/systemd/resolved.conf.d/10-agy-no-stub.conf
[Resolve]
DNSStubListener=no
EOF

cat <<'EOF' > /etc/systemd/system/agy-ipv4-dns.service
[Unit]
Description=Local IPv4-first DNS proxy (instant NODATA for AAAA over macOS TUN)
After=network-online.target systemd-resolved.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/python3 -I /usr/local/sbin/agy-ipv4-dns
Restart=always
RestartSec=1

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl restart systemd-resolved
systemctl enable --now agy-ipv4-dns.service
systemctl restart agy-ipv4-dns.service

sed -i -E 's/^hosts:.*/hosts: files dns/' /etc/nsswitch.conf
rm -f /etc/resolv.conf
cat <<'EOF' > /etc/resolv.conf
# Managed by agy-setup: local agy-ipv4-dns (instant NODATA for AAAA) + fast timeout
nameserver 127.0.0.1
options edns0 trust-ad timeout:1 attempts:2
EOF
chmod 0644 /etc/resolv.conf

echo "==> [2/7] Installing base system packages, zram swap (lz4), OpenJDK 21 + 25, Playwright Chromium deps, bubblewrap, poppler-utils, python3, tmux, headless keyring"
apt-get update -qq
EXTRA_KMOD_PKGS=()
if apt-cache show "linux-modules-extra-$(uname -r)" >/dev/null 2>&1; then
  EXTRA_KMOD_PKGS+=("linux-modules-extra-$(uname -r)")
fi
while IFS= read -r _kpkg; do
  _epkg="${_kpkg/#linux-image-/linux-modules-extra-}"
  if [ -n "$_epkg" ] && apt-cache show "$_epkg" >/dev/null 2>&1; then
    EXTRA_KMOD_PKGS+=("$_epkg")
  fi
done < <(dpkg-query -W -f='${Package}\n' 'linux-image-[0-9]*-generic' 2>/dev/null || true)

apt-get install -y -qq \
  ca-certificates curl wget gnupg lsb-release apt-transport-https \
  git tmux jq btop bubblewrap ripgrep unzip zip xz-utils tar file procps psmisc lsof \
  systemd-zram-generator "${EXTRA_KMOD_PKGS[@]}" \
  openjdk-21-jdk openjdk-25-jdk-headless java-common poppler-utils \
  python3 python3-venv python3-pip python3-secretstorage python3-cryptography python3-gi \
  dbus-user-session gnome-keyring libsecret-1-0 libsecret-tools \
  libnspr4 libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libcups2t64 libdrm2 libdbus-1-3 \
  libxkbcommon0 libatspi2.0-0t64 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 \
  libgbm1 libcairo2 libpango-1.0-0 libasound2t64 fonts-liberation fonts-noto-color-emoji

cat <<'EOF' > /etc/systemd/zram-generator.conf
[zram0]
zram-size = min(ram / 2, 6144)
compression-algorithm = lz4
swap-priority = 100
EOF
modprobe zram || true
systemctl daemon-reload
systemctl start dev-zram0.swap
swapon --show

update-java-alternatives --set java-1.21.0-openjdk-arm64 || true

echo "==> [3/7] Installing official Docker Engine (system dockerd, CgroupDriver=systemd)"
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.asc ]; then
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
fi
cat <<EOF > /etc/apt/sources.list.d/docker.list
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "${VERSION_CODENAME}") stable
EOF

if [ ! -f /etc/apt/keyrings/githubcli-archive-keyring.gpg ]; then
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
  chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
fi
cat <<EOF > /etc/apt/sources.list.d/github-cli.list
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main
EOF

if [ ! -f /etc/apt/keyrings/nodesource.gpg ]; then
  curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key | gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg
  chmod a+r /etc/apt/keyrings/nodesource.gpg
fi
cat <<EOF > /etc/apt/sources.list.d/nodesource.list
deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main
EOF

apt-get update -qq
apt-get install -y -qq \
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
  gh nodejs

mkdir -p /etc/docker
DAEMON_TMP="$(mktemp /tmp/docker-daemon.XXXXXX.json)"
cat <<'EOF' > "$DAEMON_TMP"
{
  "exec-opts": ["native.cgroupdriver=systemd"],
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "50m",
    "max-file": "3"
  }
}
EOF
if [ ! -f /etc/docker/daemon.json ] || ! cmp -s "$DAEMON_TMP" /etc/docker/daemon.json; then
  install -m 0644 "$DAEMON_TMP" /etc/docker/daemon.json
  systemctl enable --now docker
  systemctl restart docker
elif ! systemctl is-active --quiet docker; then
  systemctl enable --now docker
fi
rm -f "$DAEMON_TMP"

CGROUP_DRIVER="$(docker info --format '{{.CgroupDriver}}')"
echo "Docker CgroupDriver=${CGROUP_DRIVER}"
if [ "$CGROUP_DRIVER" != "systemd" ]; then
  echo "ERROR: Expected Docker CgroupDriver=systemd, got ${CGROUP_DRIVER}" >&2
  exit 1
fi

echo "==> [4/7] Enabling Node.js 22 Corepack (npm, pnpm, yarn) & installing Grok Build + OpenAI Codex CLI"
corepack enable
export COREPACK_ENABLE_DOWNLOAD_PROMPT=0
corepack prepare pnpm@latest --activate || true
corepack prepare yarn@stable --activate || true
npm install -g @xai-official/grok @openai/codex
echo "Node: $(node -v), npm: $(npm -v), grok: $(grok --version), codex: $(codex --version)"

echo "==> [5/7] Creating isolated non-sudo users agy-coord and agy-exec (chmod 0700)"
for u in agy-coord agy-exec; do
  if ! id -u "$u" >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G docker "$u"
  else
    usermod -s /bin/bash -aG docker "$u"
  fi
  gpasswd -d "$u" sudo >/dev/null 2>&1 || true
  gpasswd -d "$u" adm >/dev/null 2>&1 || true
  rm -f "/etc/sudoers.d/$u"
  chown "$u:$u" "/home/$u"
  chmod 0700 "/home/$u"
  loginctl enable-linger "$u"
  systemctl start "user@$(id -u "$u").service"
done

echo "==> [6/7] Installing /usr/local/bin/agy-unlock-keyring, agy-trust, and agy-as helpers"
cat <<'UNLOCK_EOF' > /usr/local/bin/agy-unlock-keyring
#!/usr/bin/env bash
set -euo pipefail

UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
export DBUS_SESSION_BUS_ADDRESS="unix:path=${XDG_RUNTIME_DIR}/bus"

if [ ! -S "${XDG_RUNTIME_DIR}/bus" ]; then
  exit 0
fi

KEYRING_DIR="$HOME/.local/share/keyrings"
mkdir -p "$KEYRING_DIR"
chmod 0700 "$HOME/.local" "$HOME/.local/share" "$KEYRING_DIR" 2>/dev/null || true

# Seed plaintext (unencrypted) login.keyring ONLY if no keyring exists yet.
# Plaintext format in gnome-keyring never locks on daemon restart or cold D-Bus activation;
# OS-level protection is enforced by chmod 0700 $HOME and 0600 login.keyring.
if [ ! -f "$KEYRING_DIR/login.keyring" ] && [ ! -f "$KEYRING_DIR/Login.keyring" ]; then
  cat <<'INI' > "$KEYRING_DIR/login.keyring"
[keyring]
display-name=Login
ctime=0
mtime=0
lock-on-idle=false
lock-after=false
INI
  chmod 0600 "$KEYRING_DIR/login.keyring"
fi

if [ ! -f "$KEYRING_DIR/default" ]; then
  printf 'login' > "$KEYRING_DIR/default"
  chmod 0600 "$KEYRING_DIR/default"
fi

if ! pgrep -u "$UID_NUM" -f "gnome-keyring-daemon" >/dev/null 2>&1; then
  eval "$(printf '' | gnome-keyring-daemon --daemonize --login 2>/dev/null || true)"
  eval "$(gnome-keyring-daemon --start --components=secrets 2>/dev/null || true)"
fi

chmod 0600 "$KEYRING_DIR"/*.keyring 2>/dev/null || true
UNLOCK_EOF
chmod 0755 /usr/local/bin/agy-unlock-keyring

cat <<'TRUST_EOF' > /usr/local/bin/agy-trust
#!/usr/bin/env python3
"""Register project directories and worktrees in agy, Claude, Codex, and Grok configs."""
import json
import os
import re
import sys
import time
import tomllib

home = os.path.expanduser("~")
user = os.path.basename(home)
projects_dir = os.path.join(home, "projects")
projects_real = os.path.realpath(projects_dir) if os.path.isdir(projects_dir) else projects_dir
settings_path = os.path.join(home, ".gemini", "antigravity-cli", "settings.json")
claude_path = os.path.join(home, ".claude", "settings.json")
codex_dir = os.path.join(home, ".codex")
codex_path = os.path.join(codex_dir, "config.toml")
grok_dir = os.path.join(home, ".grok")
grok_trust_path = os.path.join(grok_dir, "trusted_folders.toml")

if not os.path.exists(settings_path):
    sys.exit(f"Missing {settings_path}; run generate-settings.py first.")

with open(settings_path, "r", encoding="utf-8") as f:
    cfg = json.load(f)

trusted = [w for w in cfg.setdefault("trustedWorkspaces", []) if os.path.exists(w)]
cfg["trustedWorkspaces"] = trusted
allow = cfg.setdefault("permissions", {}).setdefault("allow", [])

filter_repo = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else None

targets = [projects_real] if os.path.isdir(projects_dir) else []
plan_dirs = []
codex_targets = []
repo_parents = set()

if os.path.isdir(projects_dir):
    repos = [filter_repo] if filter_repo else sorted(os.listdir(projects_dir))
    for repo in repos:
        if not repo or repo.startswith("."):
            continue
        repo_dir = os.path.join(projects_dir, repo)
        if not os.path.isdir(repo_dir):
            continue
        repo_real = os.path.realpath(repo_dir)
        targets.append(repo_real)
        repo_parents.add(repo_real)
        if user == "agy-coord":
            plan_dir = os.path.join(repo_dir, "plan")
            plan_dirs.append(os.path.realpath(plan_dir) if os.path.exists(plan_dir) else plan_dir)
            coord_dir = os.path.join(repo_dir, "coordinator")
            if os.path.isdir(coord_dir):
                codex_targets.append(os.path.realpath(coord_dir))
        elif user == "agy-exec":
            main_dir = os.path.join(repo_dir, "main")
            if os.path.isdir(main_dir):
                codex_targets.append(os.path.realpath(main_dir))
        for sub in sorted(os.listdir(repo_dir)):
            if sub.startswith("."):
                continue
            sub_path = os.path.join(repo_dir, sub)
            if os.path.isdir(sub_path):
                sub_real = os.path.realpath(sub_path)
                targets.append(sub_real)
                if user == "agy-exec" and sub.startswith("step-"):
                    codex_targets.append(sub_real)
                elif user == "agy-exec" and sub == "steps":
                    for nested in sorted(os.listdir(sub_path)):
                        nested_path = os.path.join(sub_path, nested)
                        if not nested.startswith(".") and os.path.isdir(nested_path):
                            nested_real = os.path.realpath(nested_path)
                            targets.append(nested_real)
                            codex_targets.append(nested_real)

added_trust = 0
for t in targets:
    if t not in trusted:
        trusted.append(t)
        added_trust += 1

added_allow = 0
for pdir in plan_dirs:
    rule = f"write_file({pdir}/)"
    if rule not in allow:
        allow.append(rule)
        added_allow += 1

# Refresh strictly absolute per-worktree deny rules (Gauntlet 4.17.0 decision 2.11: relative rules crash agy 1.5.22 sandbox)
agy_repo_suffixes = [
    "gauntlet/", ".claude/", ".agents/", ".gemini/", ".grok/", ".codex/", ".qwen/", ".kimi-code/",
    "CLAUDE.md", "GEMINI.md", "QWEN.md", "AGENTS.md", "AGENTS.override.md",
    ".qwenignore", ".agentignore", ".aiignore", ".mcp.json",
    ".github/workflows/gauntlet.yml", ".github/workflows/gauntlet-kit.yml",
    ".github/workflows/gauntlet-weekly.yml", ".github/workflows/worker-patch.yml", ".gitlab-ci.yml",
    "CODEOWNERS", ".github/CODEOWNERS", ".gitlab/CODEOWNERS", ".git/",
]
all_git_wts = []
if os.path.isdir(projects_dir):
    for r_entry in sorted(os.listdir(projects_dir)):
        if r_entry.startswith("."):
            continue
        r_dir = os.path.join(projects_dir, r_entry)
        if not os.path.isdir(r_dir):
            continue
        for s_entry in sorted(os.listdir(r_dir)):
            if s_entry.startswith("."):
                continue
            s_path = os.path.join(r_dir, s_entry)
            if not os.path.isdir(s_path):
                continue
            if os.path.exists(os.path.join(s_path, ".git")):
                all_git_wts.append(os.path.realpath(s_path))
            elif s_entry == "steps":
                for n_entry in sorted(os.listdir(s_path)):
                    n_path = os.path.join(s_path, n_entry)
                    if not n_entry.startswith(".") and os.path.isdir(n_path) and os.path.exists(os.path.join(n_path, ".git")):
                        all_git_wts.append(os.path.realpath(n_path))
all_git_wts = sorted(set(all_git_wts))
perm_re = re.compile(r"^([a-z_]+)\((.*)\)$", re.S)
non_path_acts = {"command", "mcp", "read_url"}
raw_deny = cfg.setdefault("permissions", {}).setdefault("deny", [])
kept_deny = []
for dr in raw_deny:
    if not isinstance(dr, str):
        continue
    dm = perm_re.match(dr)
    if not dm:
        continue
    d_act, d_tgt = dm.group(1), dm.group(2)
    if d_act not in non_path_acts:
        if not d_tgt or not os.path.isabs(d_tgt) or d_tgt.startswith("~") or "<" in d_tgt or ">" in d_tgt:
            continue
        if d_tgt.startswith(projects_real + os.sep) and not any(d_tgt == wt or d_tgt.startswith(wt + os.sep) for wt in all_git_wts):
            continue
    if dr not in kept_deny:
        kept_deny.append(dr)
wt_rules = []
for wt in all_git_wts:
    wt_c = wt.rstrip(os.sep) or os.sep
    for sfx in agy_repo_suffixes:
        wt_rules.append(f"write_file({wt_c}/{sfx})")
merged_deny = list(wt_rules)
for dr in kept_deny:
    if dr not in merged_deny:
        merged_deny.append(dr)
cfg["permissions"]["deny"] = merged_deny

tmp = f"{settings_path}.tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.chmod(tmp, 0o600)
os.replace(tmp, settings_path)

if os.path.exists(claude_path):
    with open(claude_path, "r", encoding="utf-8") as f:
        ccfg = json.load(f)
    cenv = ccfg.setdefault("env", {})
    cenv.pop("GAUNTLET_GRADLE_ARGS", None)
    cenv["DISABLE_AUTOUPDATER"] = "1"
    cenv["BASH_DEFAULT_TIMEOUT_MS"] = "600000"
    cenv["BASH_MAX_TIMEOUT_MS"] = "5400000"
    raw_callow = ccfg.setdefault("permissions", {}).setdefault("allow", [])
    callow = []
    for item in raw_callow:
        if isinstance(item, str) and item.startswith("Write(") and item.endswith(")"):
            edit_item = "Edit(" + item[len("Write("):]
            if edit_item not in raw_callow and edit_item not in callow:
                callow.append(edit_item)
            continue
        if item not in callow:
            callow.append(item)
    if user == "agy-coord" and plan_dirs:
        for pdir in plan_dirs:
            for prefix in ("Read", "Edit"):
                crule = f"{prefix}({pdir}/**)"
                if crule not in callow:
                    callow.append(crule)
    ccfg["permissions"]["allow"] = callow
    ctmp = f"{claude_path}.tmp"
    with open(ctmp, "w", encoding="utf-8") as f:
        json.dump(ccfg, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.chmod(ctmp, 0o600)
    os.replace(ctmp, claude_path)

# Update targeted trust entries in ~/.codex/config.toml (NEVER trust ~/projects or ~/projects/<repo>,
# and NEVER set sandbox_mode or [sandbox_workspace_write] so repo default_permissions="gauntlet" works).
os.makedirs(codex_dir, mode=0o700, exist_ok=True)
os.chmod(codex_dir, 0o700)
codex_header = (
    "# User-level Codex CLI config (managed by agy-setup / agy-trust).\n"
    "# IMPORTANT: Do NOT set sandbox_mode or [sandbox_workspace_write] here;\n"
    "# in Codex 0.172+ that disables the project's default_permissions = \"gauntlet\" profile.\n"
    "# Only exact working directories (coordinator, main, step-*) are trusted below so\n"
    "# temporary worktrees for external read-only subagent cards do NOT inherit trust.\n"
)
existing_codex = ""
if os.path.exists(codex_path):
    with open(codex_path, "r", encoding="utf-8") as f:
        existing_codex = f.read()
if not existing_codex.strip():
    existing_codex = codex_header

# Collect all direct repo parents under ~/projects even when filter_repo is passed
all_repo_parents = set(repo_parents)
if os.path.isdir(projects_dir):
    for r in os.listdir(projects_dir):
        rp = os.path.join(projects_dir, r)
        if not r.startswith(".") and os.path.isdir(rp):
            all_repo_parents.add(os.path.realpath(rp))

# Parse existing TOML into preamble + [header] blocks
lines = existing_codex.splitlines(keepends=True)
preamble = []
blocks = []
cur_header = None
cur_lines = []
for line in lines:
    stripped = line.strip()
    if stripped.startswith("[") and stripped.endswith("]"):
        if cur_header is not None:
            blocks.append((cur_header, cur_lines))
        cur_header = stripped
        cur_lines = [line]
    elif cur_header is None:
        preamble.append(line)
    else:
        cur_lines.append(line)
if cur_header is not None:
    blocks.append((cur_header, cur_lines))

proj_hdr_re = re.compile(r'^\[projects\."((?:[^"\\]|\\.)*)"\]$')
seen_codex = set()
kept_blocks = []
for hdr, blines in blocks:
    m = proj_hdr_re.match(hdr)
    if not m:
        kept_blocks.append((hdr, blines))
        continue
    raw_path = m.group(1).replace('\\"', '"').replace("\\\\", "\\")
    norm_path = os.path.realpath(raw_path) if os.path.exists(raw_path) else raw_path
    # Never allow parent dirs (~/projects or ~/projects/<repo>) to hold trust
    if norm_path == projects_real or norm_path in all_repo_parents:
        continue
    # Prune deleted worktrees under ~/projects/
    if norm_path.startswith(projects_real + os.sep) and not os.path.exists(raw_path):
        continue
    if norm_path in codex_targets:
        seen_codex.add(norm_path)
        body = "".join(blines)
        if re.search(r'(?m)^\s*trust_level\s*=', body):
            body = re.sub(r'(?m)^(\s*trust_level\s*=\s*).*$', r'\1"trusted"', body)
        else:
            if not body.endswith("\n"):
                body += "\n"
            body += 'trust_level = "trusted"\n'
        kept_blocks.append((hdr, [body]))
    else:
        kept_blocks.append((hdr, blines))

added_codex = 0
for ct in codex_targets:
    if ct not in seen_codex:
        esc = ct.replace("\\", "\\\\").replace('"', '\\"')
        hdr = f'[projects."{esc}"]'
        kept_blocks.append((hdr, [f'{hdr}\ntrust_level = "trusted"\n']))
        seen_codex.add(ct)
        added_codex += 1

parts = []
preamble_text = "".join(preamble).rstrip()
if preamble_text:
    parts.append(preamble_text)
for _, blines in kept_blocks:
    btext = "".join(blines).strip()
    if btext:
        parts.append(btext)
new_codex = "\n\n".join(parts) + "\n"

parsed_codex = tomllib.loads(new_codex)
codex_total = len(parsed_codex.get("projects", {}))
codex_tmp = f"{codex_path}.tmp"
with open(codex_tmp, "w", encoding="utf-8") as f:
    f.write(new_codex)
os.chmod(codex_tmp, 0o600)
os.replace(codex_tmp, codex_path)

# Update targeted trust entries in ~/.grok/trusted_folders.toml (same exact working dirs as Codex)
os.makedirs(grok_dir, mode=0o700, exist_ok=True)
os.chmod(grok_dir, 0o700)
existing_grok = {}
if os.path.exists(grok_trust_path):
    try:
        with open(grok_trust_path, "rb") as f:
            parsed_grok = tomllib.load(f)
        if isinstance(parsed_grok.get("folders"), dict):
            existing_grok = parsed_grok["folders"]
    except Exception:
        existing_grok = {}

now_ts = int(time.time())
merged_grok = {}
for raw_path, entry in existing_grok.items():
    norm_path = os.path.realpath(raw_path) if os.path.exists(raw_path) else raw_path
    if norm_path == projects_real or norm_path in all_repo_parents:
        continue
    if norm_path.startswith(projects_real + os.sep) and not os.path.exists(raw_path):
        continue
    if isinstance(entry, dict):
        merged_grok[norm_path] = dict(entry)

added_grok = 0
for gt in codex_targets:
    if gt not in merged_grok:
        merged_grok[gt] = {"trusted": True, "decided_at": now_ts}
        added_grok += 1
    else:
        merged_grok[gt]["trusted"] = True
        merged_grok[gt].setdefault("decided_at", now_ts)

grok_blocks = []
for gpath in sorted(merged_grok.keys()):
    entry = merged_grok[gpath]
    esc = gpath.replace("\\", "\\\\").replace('"', '\\"')
    trusted_val = "true" if entry.get("trusted", True) else "false"
    decided_at = int(entry.get("decided_at", now_ts))
    grok_blocks.append(f'[folders."{esc}"]\ntrusted = {trusted_val}\ndecided_at = {decided_at}\n')

new_grok = "\n".join(grok_blocks)
if new_grok:
    tomllib.loads(new_grok)
grok_tmp = f"{grok_trust_path}.tmp"
with open(grok_tmp, "w", encoding="utf-8") as f:
    f.write(new_grok)
os.chmod(grok_tmp, 0o600)
os.replace(grok_tmp, grok_trust_path)
grok_total = len(merged_grok)

print(
    f"[{user}] trustedWorkspaces: +{added_trust} (total={len(trusted)}), "
    f"plan allow: +{added_allow}, codex projects: +{added_codex} (total={codex_total}), "
    f"grok folders: +{added_grok} (total={grok_total})"
)
TRUST_EOF
chmod 0755 /usr/local/bin/agy-trust

cat <<'AS_EOF' > /usr/local/bin/agy-as
#!/usr/bin/env bash
set -euo pipefail
if [ $# -lt 1 ]; then
  echo "Usage: agy-as <agy-coord|agy-exec> [command...]" >&2
  exit 1
fi
TARGET_USER="$1"
shift
if [ "$TARGET_USER" != "agy-coord" ] && [ "$TARGET_USER" != "agy-exec" ]; then
  echo "Error: target user must be agy-coord or agy-exec" >&2
  exit 1
fi
if [ $# -eq 0 ]; then
  exec sudo -iu "$TARGET_USER"
else
  exec sudo -iu "$TARGET_USER" -- bash -lc "$*"
fi
AS_EOF
chmod 0755 /usr/local/bin/agy-as

cat <<'CARD_EOF' > /usr/local/bin/agy-card-check
#!/usr/bin/env python3
"""Delegate headless stream check to Gauntlet 4.17.0 repo agy_card_check.py (--reviewer / --out)."""
import os, subprocess, sys

argv = sys.argv[1:]
if not argv or argv[0] in ("-h", "--help"):
    sys.exit("Usage: agy-card-check [--reviewer] <run.ndjson> [--out <report.md>] [<project>]")

fwd, pos = [], []
i = 0
while i < len(argv):
    if argv[i] == "--reviewer":
        fwd.append("--reviewer")
        i += 1
    elif argv[i] == "--out":
        if i + 1 >= len(argv):
            sys.exit("agy-card-check: --out requires a path")
        fwd.extend(["--out", argv[i + 1]])
        i += 2
    elif argv[i].startswith("--out="):
        fwd.append(argv[i])
        i += 1
    else:
        pos.append(argv[i])
        i += 1

if not pos or len(pos) > 2:
    sys.exit("Usage: agy-card-check [--reviewer] <run.ndjson> [--out <report.md>] [<project>]")

src = pos[0]
project = pos[1] if len(pos) == 2 else os.getcwd()
checker = os.path.join(project, "gauntlet/adapters/antigravity/agy_card_check.py")
if not os.path.isfile(checker):
    top = subprocess.run(["git", "-C", project, "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip()
    if top:
        checker = os.path.join(top, "gauntlet/adapters/antigravity/agy_card_check.py")
if not os.path.isfile(checker):
    sys.exit(f"agy-card-check: missing {checker}")

sys.exit(subprocess.call([sys.executable, "-I", "-B", checker, *fwd, src]))
CARD_EOF
chmod 0755 /usr/local/bin/agy-card-check

echo "==> [7/7] System provisioning complete"
