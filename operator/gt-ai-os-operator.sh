#!/usr/bin/env bash
# ================================================================
#  GT AI OS — Operator CLI (install, update, validate, nuke)
#
#  Standalone entrypoint: curl the published script, chmod +x, run.
#  With no arguments, shows an interactive menu to pick a function.
#
#  Published URL (GT-AI-OS-Instructions):
#    https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/main/operator/gt-ai-os-operator.sh
#
#  Usage:
#    curl -fsSL <url> -o gt-ai-os-operator.sh
#    chmod +x gt-ai-os-operator.sh
#    ./gt-ai-os-operator.sh
#    ./gt-ai-os-operator.sh --interactive
#    ./gt-ai-os-operator.sh --non-interactive [--lan-ip ...] [--version ...] ...
#    ./gt-ai-os-operator.sh --validate [--namespace ...] [--lan-ip ...]
#    ./gt-ai-os-operator.sh --upgrade-interactive [--namespace ...] [--version ...]
#    ./gt-ai-os-operator.sh --upgrade-non-interactive --version ... [--namespace ...]
#    ./gt-ai-os-operator.sh --nuke [--yes] [--nuke-clear-auth]
# ================================================================
set -euo pipefail

DEFAULT_RAW_URL="https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/main/operator/gt-ai-os-operator.sh"
OPERATOR_SCRIPT_ID="gt-ai-os-operator-2026-05-26-nuke2"
OPERATOR_SYSTEM_CMD="/usr/local/bin/gt-ai-os-operator"
DEFAULT_INTERACTIVE_INSTALL_DIR="${GT_AI_OS_INSTALL_DIR:-${HOME}/gt-ai-os-install}"
DEFAULT_OPERATOR_SCRIPTS_DIR="/var/lib/gt-ai-os/operator-scripts"
DEFAULT_RELEASE_REPO="GT-Edge-AI-Internal/gt-ai-os-release"
DEFAULT_NAMESPACE="gt-ai-os-prod"
DEFAULT_VERSION_INTERACTIVE="latest"
API_BASE_URL="${GT_AI_OS_GITHUB_API_BASE_URL:-https://api.github.com}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'

COMMAND_MODE=""
PRIVILEGED_REEXEC=0
NUKE_YES=0
NUKE_CLEAR_AUTH=0
GT_AI_OS_OPERATOR_INSTALL_TMPDIR=""

banner() {
  [[ -t 1 ]] && clear
  echo -e "${CYAN}${BOLD}"
  echo "  ╔══════════════════════════════════════════════╗"
  echo "  ║     GT AI OS  —  Operator CLI                ║"
  echo "  ╚══════════════════════════════════════════════╝"
  echo -e "${RESET}"
}
step() { echo -e "\n${BOLD}${CYAN}▶  $*${RESET}"; }
ok()   { echo -e "  ${GREEN}✔  $*${RESET}"; }
warn() { echo -e "  ${YELLOW}⚠  $*${RESET}"; }
info() { echo -e "  ${DIM}    $*${RESET}"; }
die()  { echo -e "\n${RED}${BOLD}✖  ERROR: $*${RESET}\n" >&2; exit 1; }

# Nuke teardown must never abort on empty grep, read EOF, or benign umount failures (set -euo pipefail).
unmount_stale_mounts() {
  local pattern="$1" label="$2"
  (
    set +e
    set +o pipefail
    local mount_list m count=0
    mount_list="$(mount 2>/dev/null | grep -F "${pattern}" | awk '{print $3}' | sort -ru)"
    if [[ -z "${mount_list}" ]]; then
      info "no ${label} mounts to unmount"
      exit 0
    fi
    while IFS= read -r m; do
      [[ -n "$m" ]] || continue
      info "umount -f -l ${m}"
      umount -f -l "$m" 2>/dev/null || true
      count=$((count + 1))
    done <<< "${mount_list}"
    ok "unmounted ${count} ${label} mount(s)"
  )
}

usage() {
  cat <<EOF
Usage: $0 [command-mode] [options]

Run with no arguments for an interactive menu (Install, Update, Validate, Nuke).

On each run, installs or refreshes the system command ${OPERATOR_SYSTEM_CMD} so you can
invoke gt-ai-os-operator from anywhere (skipped when already up to date).

Command modes (optional — skip the menu when set):
  --interactive              Install: download operator scripts, run install-ai-os.sh wizard
  --non-interactive          Install: full local-dev bootstrap with gt-ai-os-admin install --yes
  --validate                 Validate install, print bootstrap-creds, curl :3001/:3002
  --upgrade-interactive      Update: sudo bash \${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh upgrade
  --upgrade-non-interactive  Update: gt-ai-os-admin release install-admin-cli, update --yes, validate
  --update-interactive       Alias for --upgrade-interactive
  --update-non-interactive   Alias for --upgrade-non-interactive
  --nuke                     Reset host (stop RKE2, unmount CSI, uninstall, wipe state)

Shared options:
  --help                     Show this help
  --version <tag|latest>     Release tag (install/upgrade; prompted when missing)
  --repo <owner/repo>        GitHub release repo (default: ${DEFAULT_RELEASE_REPO})
  --github-token <pat>       Fine-grained PAT for ${DEFAULT_RELEASE_REPO}
  --github-username <u>      GitHub login (auto-detected from token when omitted)
  --namespace <name>         Kubernetes namespace (default: ${DEFAULT_NAMESPACE})
  --operator-scripts-dir <d> Operator scripts dir (default: ${DEFAULT_OPERATOR_SCRIPTS_DIR})

Install-only:
  --install-dir <dir>        Extract operator scripts here (default: ${DEFAULT_INTERACTIVE_INSTALL_DIR})
  --lan-ip <ip>              Static LAN IP for :3001 / :3002 (no https, no port)

Validate-only:
  --lan-ip <ip>              Static LAN IP (prompted when missing)

Upgrade-interactive-only:
  --namespace <name>         Prefill NAMESPACE / GT_AI_OS_NAMESPACE
  --version <tag>            Prefill TO_VERSION / GT_AI_OS_UPGRADE_TO_VERSION

Upgrade-non-interactive-only:
  --version <tag>            Target release (required or prompted)
  --namespace <name>         Target namespace (default: ${DEFAULT_NAMESPACE})

Nuke-only:
  --yes                      Skip typing YES confirmation
  --nuke-clear-auth          Also remove /var/lib/gt-ai-os/admin

Environment aliases:
  GITHUB_TOKEN / GT_AI_OS_GITHUB_TOKEN
  GITHUB_USERNAME
  VERSION / GT_AI_OS_RELEASE_VERSION
  TO_VERSION / GT_AI_OS_UPGRADE_TO_VERSION
  LAN_IP / GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST
  NAMESPACE / GT_AI_OS_NAMESPACE
  GT_AI_OS_INSTALL_DIR (interactive extract dir)
  GT_AI_OS_OPERATOR_SCRIPTS_DIR (default: ${DEFAULT_OPERATOR_SCRIPTS_DIR})
  GT_AI_OS_CNPG_ROLLOUT_TIMEOUT (ARM; default 20m in non-interactive)

Examples:
  $0
  $0 --interactive
  $0 --non-interactive --version v3.0.0-dev-1.8 --lan-ip 10.1.0.211
  $0 --validate --namespace gt-ai-os-prod --lan-ip 10.1.0.211
  $0 --update-interactive --namespace gt-ai-os-prod --version v3.0.0-dev-1.8
  $0 --update-non-interactive --version v3.0.0-dev-1.8 --namespace gt-ai-os-prod
  $0 --nuke --yes --nuke-clear-auth

Published operator CLI URL:
  ${DEFAULT_RAW_URL}
EOF
}

prompt_install_style() {
  echo
  echo -e "  ${BOLD}Install — choose style:${RESET}"
  echo "    1) Interactive (wizard — recommended)"
  echo "    2) Non-interactive (automation)"
  echo
  local sub=""
  read -r -p "  -> " sub
  case "$sub" in
    1) COMMAND_MODE="interactive" ;;
    2) COMMAND_MODE="non-interactive" ;;
    *) die "Invalid choice: ${sub}" ;;
  esac
}

prompt_upgrade_style() {
  echo
  echo -e "  ${BOLD}Update — choose style:${RESET}"
  echo "    1) Interactive (prompts for namespace and release)"
  echo "    2) Non-interactive (flags or prompts, then update --yes)"
  echo
  local sub=""
  read -r -p "  -> " sub
  case "$sub" in
    1) COMMAND_MODE="upgrade-interactive" ;;
    2) COMMAND_MODE="upgrade-non-interactive" ;;
    *) die "Invalid choice: ${sub}" ;;
  esac
}

prompt_command_mode() {
  banner
  echo -e "  ${BOLD}What do you want to do?${RESET}\n"
  echo "    1) Install"
  echo "    2) Update (upgrade release)"
  echo "    3) Validate & sign in"
  echo "    4) Nuke (reset host for reinstall)"
  echo
  echo "    h) Help"
  echo "    q) Quit"
  echo
  local choice=""
  while true; do
    read -r -p "  -> " choice
    case "$choice" in
      1)
        prompt_install_style
        return 0
        ;;
      2)
        prompt_upgrade_style
        return 0
        ;;
      3)
        COMMAND_MODE="validate"
        return 0
        ;;
      4)
        COMMAND_MODE="nuke"
        return 0
        ;;
      h|H)
        echo
        usage
        echo
        ;;
      q|Q)
        exit 0
        ;;
      *)
        warn "Enter 1, 2, 3, 4, h, or q"
        ;;
    esac
  done
}

ask() {
  local var="$1" prompt="$2" default="${3:-}" secret="${4:-}"
  [[ -n "${!var:-}" ]] && return 0
  local hint=""
  [[ -n "$default" ]] && hint=" ${DIM}[${default}]${RESET}"
  echo -e "  ${YELLOW}?${RESET}  ${BOLD}${prompt}${RESET}${hint}"
  if [[ "$secret" == "secret" ]]; then
    read -r -s -p "    -> " value
    echo
  else
    read -r -p "    -> " value
  fi
  [[ -z "$value" && -n "$default" ]] && value="$default"
  [[ -z "$value" ]] && die "${prompt} is required."
  printf -v "$var" '%s' "$value"
}

check_deps() {
  local dep
  for dep in curl python3 sudo; do
    command -v "$dep" >/dev/null 2>&1 || die "Required command not found: ${dep}"
  done
}

resolve_script_path() {
  local src="$0"
  if [[ "$src" != /* ]]; then
    src="$(cd "$(dirname "$src")" && pwd)/$(basename "$src")"
  fi
  if command -v readlink >/dev/null 2>&1; then
    local resolved
    resolved="$(readlink -f "$src" 2>/dev/null || true)"
    [[ -n "$resolved" ]] && src="$resolved"
  fi
  printf '%s\n' "$src"
}

file_sha256() {
  sha256sum "$1" | awk '{print $1}'
}

operator_system_command_needs_install() {
  local src="$1"
  [[ "$src" == "$OPERATOR_SYSTEM_CMD" ]] && return 1
  [[ ! -f "$OPERATOR_SYSTEM_CMD" ]] && return 0
  [[ "$(file_sha256 "$src")" != "$(file_sha256 "$OPERATOR_SYSTEM_CMD")" ]]
}

install_operator_system_command() {
  local src
  src="$(resolve_script_path)"
  [[ -f "$src" ]] || die "Could not resolve operator script path: $0"
  operator_system_command_needs_install "$src" || return 0

  if [[ ${EUID:-0} -eq 0 ]]; then
    install -m 0755 "$src" "$OPERATOR_SYSTEM_CMD"
  elif sudo install -m 0755 "$src" "$OPERATOR_SYSTEM_CMD"; then
    :
  else
    warn "Could not install system command to ${OPERATOR_SYSTEM_CMD} (sudo required)."
    info "Run manually: sudo install -m 0755 \"${src}\" \"${OPERATOR_SYSTEM_CMD}\""
    return 0
  fi
  ok "System command installed: ${OPERATOR_SYSTEM_CMD}"
  info "Run: gt-ai-os-operator"
}

ensure_operator_system_command() {
  command -v sudo >/dev/null 2>&1 || {
    warn "sudo not found; skipping install of ${OPERATOR_SYSTEM_CMD}"
    return 0
  }
  install_operator_system_command
}

check_deps_noninteractive() {
  check_deps
  [[ ${EUID:-0} -eq 0 ]] || die "This command must run as root (use sudo or allow the script to re-exec with sudo)."
  command -v tar >/dev/null 2>&1 || die "Required command not found: tar"
}

setup_admin_env() {
  export GT_AI_OS_ADMIN_CONFIG_DIR="${GT_AI_OS_ADMIN_CONFIG_DIR:-/var/lib/gt-ai-os/admin}"
  export PATH="/var/lib/rancher/rke2/bin:/usr/local/bin:${PATH}"
  export KUBECONFIG="${KUBECONFIG:-/etc/rancher/rke2/rke2.yaml}"
}

run_admin_cli() {
  setup_admin_env
  if [[ ${EUID:-0} -eq 0 ]]; then
    gt-ai-os-admin "$@"
  else
    sudo env \
      GT_AI_OS_ADMIN_CONFIG_DIR="${GT_AI_OS_ADMIN_CONFIG_DIR}" \
      KUBECONFIG="${KUBECONFIG}" \
      PATH="${PATH}" \
      gt-ai-os-admin "$@"
  fi
}

github_api() {
  curl -fsSL \
    -H "Accept: ${GH_ACCEPT:-application/vnd.github+json}" \
    -H "Authorization: Bearer ${GT_AI_OS_GITHUB_TOKEN}" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$@"
}

explain_pat_requirements() {
  step "GitHub personal access token"
  echo -e "  GT AI OS installs from published releases in ${BOLD}${RELEASE_REPO}${RESET}."
  echo -e "  Create a ${BOLD}fine-grained${RESET} token at:"
  info "https://github.com/settings/personal-access-tokens/new"
  echo
  echo -e "  Required repository access:"
  info "Repository: GT-Edge-AI-Internal/gt-ai-os-release"
  info "Contents: Read-only"
  info "Metadata: Read"
  echo
  echo -e "  If your org uses SSO, ${BOLD}authorize the token for GT-Edge-AI-Internal${RESET} after creation."
  echo
}

fetch_github_username() {
  local login=""
  login="$(github_api "${API_BASE_URL}/user" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("login",""))' 2>/dev/null || true)"
  [[ -n "$login" ]] || die "Could not resolve GitHub username from token."
  printf '%s\n' "$login"
}

collect_github_auth() {
  GT_AI_OS_GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
  GITHUB_USERNAME="${GITHUB_USERNAME:-}"

  if [[ -n "$GT_AI_OS_GITHUB_TOKEN" && -n "$GITHUB_USERNAME" ]]; then
    ok "Using GitHub credentials (${GITHUB_USERNAME})"
    export GITHUB_TOKEN="$GT_AI_OS_GITHUB_TOKEN"
    export GT_AI_OS_GITHUB_TOKEN GITHUB_USERNAME
    return 0
  fi

  if [[ -n "$GT_AI_OS_GITHUB_TOKEN" && -z "$GITHUB_USERNAME" ]]; then
    GITHUB_USERNAME="$(fetch_github_username)"
    ok "Detected GitHub username: ${GITHUB_USERNAME}"
    export GITHUB_TOKEN="$GT_AI_OS_GITHUB_TOKEN"
    export GT_AI_OS_GITHUB_TOKEN GITHUB_USERNAME
    return 0
  fi

  explain_pat_requirements
  ask GT_AI_OS_GITHUB_TOKEN "GitHub personal access token" "" secret
  export GT_AI_OS_GITHUB_TOKEN GITHUB_TOKEN="$GT_AI_OS_GITHUB_TOKEN"

  echo -e "  ${YELLOW}?${RESET}  ${BOLD}Your GitHub username${RESET} ${DIM}[auto-detect from token]${RESET}"
  read -r -p "    -> " _username_input
  if [[ -z "$_username_input" ]]; then
    GITHUB_USERNAME="$(fetch_github_username)"
    ok "Detected GitHub username: ${GITHUB_USERNAME}"
  else
    GITHUB_USERNAME="$_username_input"
  fi
  export GITHUB_USERNAME
}

ensure_github_auth_for_upgrade() {
  setup_admin_env
  if command -v gt-ai-os-admin >/dev/null 2>&1 && gt-ai-os-admin auth status --require-github &>/dev/null; then
    ok "Using stored GitHub auth from ${GT_AI_OS_ADMIN_CONFIG_DIR}"
    return 0
  fi
  collect_github_auth
  verify_release_repo_access
}

verify_release_repo_access() {
  step "Verify GitHub access to ${RELEASE_REPO}"
  github_api --connect-timeout 30 --max-time 120 \
    "${API_BASE_URL}/repos/${RELEASE_REPO}" -o /dev/null \
    || die "Token cannot read ${RELEASE_REPO}. Use a fine-grained PAT scoped to that repo and approve org SSO for GT-Edge-AI-Internal."
  ok "Token verified for: ${GITHUB_USERNAME:-unknown}"
}

detect_platform() {
  case "$(uname -m)" in
    x86_64|amd64) PLATFORM=linux-amd64 ;;
    aarch64|arm64) PLATFORM=linux-arm64 ;;
    *) die "unsupported architecture: $(uname -m)" ;;
  esac
  export PLATFORM
}

default_lan_ip_hint() {
  local ip=""
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [[ -n "$ip" ]] && printf '%s' "$ip" || printf '%s' "10.0.0.10"
}

normalize_lan_ip() {
  local value="$1"
  value="${value#https://}"
  value="${value#http://}"
  value="${value%%/*}"
  value="${value%%:*}"
  printf '%s' "$value"
}

validate_lan_ip() {
  local ip="$1"
  [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || \
    die "LAN IP must be numbers and dots only (example: 10.1.0.211). Got: ${ip}"
}

collect_non_interactive_inputs() {
  step "Non-interactive install settings"
  info "Press Enter to accept [defaults] where shown."

  LAN_IP="${LAN_IP:-${GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST:-}}"
  LAN_IP="$(normalize_lan_ip "$LAN_IP")"
  ask LAN_IP "Server static LAN IP (browser address, no https, no :3001)" "$(default_lan_ip_hint)"
  LAN_IP="$(normalize_lan_ip "$LAN_IP")"
  validate_lan_ip "$LAN_IP"
  export LAN_IP GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST="$LAN_IP"

  VERSION="${VERSION:-${GT_AI_OS_RELEASE_VERSION:-latest}}"
  ask VERSION "GT AI OS release tag to install (Enter for latest published)" "latest"

  NAMESPACE="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-$DEFAULT_NAMESPACE}}"
  ask NAMESPACE "Kubernetes namespace" "$DEFAULT_NAMESPACE"
  export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"
}

collect_validate_inputs() {
  step "Validate settings"
  info "Press Enter to accept [defaults] where shown."

  NAMESPACE="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-$DEFAULT_NAMESPACE}}"
  ask NAMESPACE "Kubernetes namespace" "$DEFAULT_NAMESPACE"
  export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"

  LAN_IP="${LAN_IP:-${GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST:-}}"
  LAN_IP="$(normalize_lan_ip "$LAN_IP")"
  ask LAN_IP "Server static LAN IP (browser address, no https, no :3001)" "$(default_lan_ip_hint)"
  LAN_IP="$(normalize_lan_ip "$LAN_IP")"
  validate_lan_ip "$LAN_IP"
  export LAN_IP GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST="$LAN_IP"
}

collect_upgrade_non_interactive_inputs() {
  step "Non-interactive upgrade settings"
  info "Press Enter to accept [defaults] where shown."

  VERSION="${VERSION:-${GT_AI_OS_RELEASE_VERSION:-${TO_VERSION:-${GT_AI_OS_UPGRADE_TO_VERSION:-}}}}"
  ask VERSION "GT AI OS release tag to upgrade to (example: v3.0.0-dev-1.8)" ""

  NAMESPACE="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-$DEFAULT_NAMESPACE}}"
  ask NAMESPACE "Kubernetes namespace" "$DEFAULT_NAMESPACE"
  export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"
  export TO_VERSION="$VERSION" GT_AI_OS_UPGRADE_TO_VERSION="$VERSION"
}

resolve_latest_version_tag() {
  if [[ "$VERSION" != "latest" ]]; then
    return 0
  fi
  VERSION="$(github_api "${API_BASE_URL}/repos/${RELEASE_REPO}/releases/latest" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))')"
  [[ -n "$VERSION" ]] || die "Could not resolve latest release tag."
  ok "Latest release: ${VERSION}"
}

verify_release_tag_published() {
  [[ -n "${VERSION:-}" ]] || die "Release version is required."
  [[ "$VERSION" == "latest" ]] && return 0
  if github_api "${API_BASE_URL}/repos/${RELEASE_REPO}/releases/tags/${VERSION}" >/dev/null 2>&1; then
    ok "Release tag found: ${VERSION}"
    return 0
  fi
  local latest=""
  latest="$(github_api "${API_BASE_URL}/repos/${RELEASE_REPO}/releases/latest" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))' 2>/dev/null || true)"
  if [[ -n "$latest" ]]; then
    die "Release tag '${VERSION}' is not published on ${RELEASE_REPO}. Latest published: ${latest}. Use --version latest or --version ${latest}."
  fi
  die "Release tag '${VERSION}' is not published on ${RELEASE_REPO}. Check: gh release list --repo ${RELEASE_REPO}"
}

cleanup_operator_install_tmpdir() {
  if [[ -n "${GT_AI_OS_OPERATOR_INSTALL_TMPDIR:-}" ]]; then
    rm -rf "$GT_AI_OS_OPERATOR_INSTALL_TMPDIR"
    GT_AI_OS_OPERATOR_INSTALL_TMPDIR=""
  fi
}

fetch_operator_scripts() {
  step "Download operator scripts (${VERSION})"
  mkdir -p "$INSTALL_DIR"

  python3 - "$VERSION" "$INSTALL_DIR" "$RELEASE_REPO" "$GT_AI_OS_GITHUB_TOKEN" "$API_BASE_URL" <<'PY'
import hashlib
import json
import sys
import tarfile
import urllib.parse
import urllib.request
from pathlib import Path

version, output_dir, repo, token, api_base_url = sys.argv[1:]
owner, name = repo.split("/", 1)
api_base_url = api_base_url.rstrip("/")
output_root = Path(output_dir)
output_root.mkdir(parents=True, exist_ok=True)

def request(url: str, accept: str = "application/vnd.github+json") -> bytes:
    req = urllib.request.Request(url)
    req.add_header("Accept", accept)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "gt-ai-os-operator-cli")
    with urllib.request.urlopen(req) as resp:
        return resp.read()

if version == "latest":
    release_url = f"{api_base_url}/repos/{urllib.parse.quote(owner)}/{urllib.parse.quote(name)}/releases/latest"
else:
    release_url = f"{api_base_url}/repos/{urllib.parse.quote(owner)}/{urllib.parse.quote(name)}/releases/tags/{urllib.parse.quote(version)}"

release = json.loads(request(release_url).decode("utf-8"))
tag = release.get("tag_name") or version
assets = {asset["name"]: asset for asset in release.get("assets", [])}

manifest_name = "release-manifest.json"
if manifest_name not in assets:
    raise SystemExit(f"release {tag} does not include {manifest_name}")

manifest_bytes = request(assets[manifest_name]["url"], "application/octet-stream")
manifest = json.loads(manifest_bytes.decode("utf-8"))
operator_asset = (manifest.get("operatorScriptsAsset") or "").strip()
if not operator_asset:
    raise SystemExit(f"release {tag} does not publish operatorScriptsAsset")

if operator_asset not in assets:
    raise SystemExit(f"release asset {operator_asset} is missing from {tag}")

def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()

checksums_name = manifest.get("checksumsAsset") or "SHA256SUMS"
checksums = {}
if checksums_name in assets:
    checksums_path = output_root / checksums_name
    checksums_path.write_bytes(request(assets[checksums_name]["url"], "application/octet-stream"))
    for line in checksums_path.read_text().splitlines():
        parts = line.strip().split()
        if len(parts) >= 2:
            checksums[parts[-1].lstrip("*")] = parts[0]

tarball_path = output_root / operator_asset
tarball_path.write_bytes(request(assets[operator_asset]["url"], "application/octet-stream"))

expected = checksums.get(operator_asset)
if expected:
    actual = file_sha256(tarball_path)
    if actual != expected:
        raise SystemExit(f"checksum mismatch for {operator_asset}: expected {expected}, got {actual}")

with tarfile.open(tarball_path, "r:gz") as archive:
    def is_within_directory(directory: Path, target: Path) -> bool:
        try:
            directory = directory.resolve()
            target = target.resolve()
            return directory == target or directory in target.parents
        except OSError:
            return False

    for member in archive.getmembers():
        member_path = output_root / member.name
        if not is_within_directory(output_root, member_path):
            raise SystemExit(f"unsafe path in operator scripts archive: {member.name}")
    archive.extractall(path=output_root)

for name in ("install-ai-os.sh", "manage-ai-os.sh"):
    if not (output_root / name).is_file():
        raise SystemExit(f"extracted bundle missing {name}")

print(json.dumps({"version": manifest.get("version") or tag}))
PY

  ok "Operator scripts extracted to ${INSTALL_DIR}"
}

resolve_ops_extract_root() {
  local root="$1"
  if [[ -f "${root}/install-ai-os.sh" ]]; then
    printf '%s\n' "$root"
    return 0
  fi
  local nested
  nested="$(find "${root}" -maxdepth 3 -type f -name install-ai-os.sh | head -1)"
  [[ -n "$nested" ]] || die "operator scripts tarball missing install-ai-os.sh"
  dirname "$nested"
}

persist_operator_scripts_tree() {
  local src="$1" version="$2" dest="$3"
  if [[ -f "${src}/gt-ai-os-admin-env.sh" ]]; then
    # shellcheck source=/dev/null
    source "${src}/gt-ai-os-admin-env.sh"
    gt_ai_os_setup_operator_env
    gt_ai_os_install_operator_scripts_tree "${src}" "${version}"
    return 0
  fi

  step "Persist operator scripts (older release bundle — no gt-ai-os-admin-env.sh)"
  install -d -m 0755 "$(dirname "${dest}")"
  install -d -m 0755 "/var/lib/gt-ai-os/admin" 2>/dev/null || true
  rm -rf "${dest}.install-staging"
  cp -a "${src}/." "${dest}.install-staging/"
  printf '%s\n' "${version}" > "${dest}.install-staging/INSTALLED_RELEASE_VERSION"
  date -u +%Y-%m-%dT%H:%M:%SZ > "${dest}.install-staging/INSTALLED_AT"
  rm -rf "${dest}"
  mv "${dest}.install-staging" "${dest}"
  ok "Operator scripts saved to ${dest}"
}

download_release_assets_by_tag() {
  local tmpdir="$1"
  local assets_json py_err
  step "Download release ${VERSION} assets"
  py_err="$(mktemp)"
  if ! assets_json="$(python3 - "$VERSION" "$tmpdir" "$RELEASE_REPO" "$PLATFORM" "$GT_AI_OS_GITHUB_TOKEN" "$API_BASE_URL" 2>"$py_err" <<'PY'
import json
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

version, tmpdir, repo, platform, token, api_base_url = sys.argv[1:]
owner, name = repo.split("/", 1)
api_base_url = api_base_url.rstrip("/")
root = Path(tmpdir)
root.mkdir(parents=True, exist_ok=True)

def request(url: str, accept: str = "application/vnd.github+json") -> bytes:
    req = urllib.request.Request(url)
    req.add_header("Accept", accept)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    req.add_header("User-Agent", "gt-ai-os-operator-cli")
    try:
        with urllib.request.urlopen(req) as resp:
            return resp.read()
    except urllib.error.HTTPError as err:
        if err.code == 404:
            raise SystemExit(
                f"HTTP 404 for {url}. Release tag {version!r} or a release asset may not be published on {repo}."
            ) from err
        raise SystemExit(f"HTTP {err.code} for {url}: {err.reason}") from err

def asset_url(release, want):
    for asset in release.get("assets", []):
        if asset.get("name") == want:
            return asset["url"]
    raise SystemExit(f"missing release asset {want} on tag {release.get('tag_name', version)}")

release = json.loads(
    request(
        f"{api_base_url}/repos/{urllib.parse.quote(owner)}/{urllib.parse.quote(name)}/releases/tags/{urllib.parse.quote(version)}"
    ).decode("utf-8")
)
admin_asset = f"gt-ai-os-admin-{platform}-{version}.tar.gz"
ops_asset = f"gt-ai-os-operator-scripts-{version}.tar.gz"
for asset_name in (admin_asset, ops_asset, "SHA256SUMS"):
    url = asset_url(release, asset_name)
    (root / asset_name if asset_name != "SHA256SUMS" else root / "SHA256SUMS").write_bytes(
        request(url, "application/octet-stream")
    )
print(json.dumps({"adminAsset": admin_asset, "opsAsset": ops_asset}))
PY
  )"; then
    if [[ -s "$py_err" ]]; then
      cat "$py_err" >&2
    fi
    rm -f "$py_err"
    die "Could not download release ${VERSION} from ${RELEASE_REPO}. Use --version latest or a published tag (gh release list --repo ${RELEASE_REPO})."
  fi
  rm -f "$py_err"
  printf '%s' "$assets_json"
}

verify_tarball_checksum() {
  local tmpdir="$1" asset="$2"
  local checksum_line
  checksum_line="$(grep -F "${asset}" "${tmpdir}/SHA256SUMS" || true)"
  [[ -n "$checksum_line" ]] || die "Checksum entry missing for ${asset} in SHA256SUMS"
  printf '%s\n' "$checksum_line" | (cd "${tmpdir}" && sha256sum -c -)
}

maybe_arm_hint() {
  case "$(uname -m 2>/dev/null || true)" in
    aarch64|arm64)
      export GT_AI_OS_CNPG_ROLLOUT_TIMEOUT="${GT_AI_OS_CNPG_ROLLOUT_TIMEOUT:-20m}"
      warn "ARM install: using GT_AI_OS_CNPG_ROLLOUT_TIMEOUT=${GT_AI_OS_CNPG_ROLLOUT_TIMEOUT}"
      ;;
  esac
}

run_validate_and_sign_in() {
  command -v gt-ai-os-admin >/dev/null 2>&1 || die "gt-ai-os-admin not found. Run install first."
  [[ -n "${NAMESPACE:-}" ]] || die "Namespace is required for validate."
  [[ -n "${LAN_IP:-}" ]] || die "LAN IP is required for validate."

  step "Validate install"
  run_admin_cli validate --namespace "${NAMESPACE}"
  run_admin_cli report --namespace "${NAMESPACE}"
  echo
  run_admin_cli bootstrap-creds --namespace "${NAMESPACE}"
  echo

  step "Check login endpoints"
  curl -kfsS "https://${LAN_IP}:3001/login" >/dev/null && ok "Control Panel :3001 reachable" \
    || die "Control Panel :3001 not reachable at https://${LAN_IP}:3001/login"
  curl -kfsS "https://${LAN_IP}:3002/login" >/dev/null && ok "Tenant App :3002 reachable" \
    || die "Tenant App :3002 not reachable at https://${LAN_IP}:3002/login"

  echo
  echo "Control Panel: https://${LAN_IP}:3001/login"
  echo "Tenant App:    https://${LAN_IP}:3002/login"
}

run_interactive_installer() {
  step "Launch interactive installer"
  info "Running: sudo -E bash ./install-ai-os.sh"
  info "Install directory: ${INSTALL_DIR}"
  cd "$INSTALL_DIR"
  export GITHUB_TOKEN="$GT_AI_OS_GITHUB_TOKEN"
  export GT_AI_OS_GITHUB_TOKEN GITHUB_USERNAME
  export GT_AI_OS_INSTALL_FROM_BOOTSTRAP=1
  sudo -E bash ./install-ai-os.sh
}

run_non_interactive_install() {
  local ops_extract ops_root admin_asset ops_asset
  setup_admin_env
  maybe_arm_hint

  step "Install OS packages and Helm (if needed)"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl git python3 tar apparmor apparmor-utils open-iscsi cryptsetup zstd
  command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

  GT_AI_OS_OPERATOR_INSTALL_TMPDIR="$(mktemp -d)"
  ops_extract="${GT_AI_OS_OPERATOR_INSTALL_TMPDIR}/operator-scripts"
  trap cleanup_operator_install_tmpdir EXIT

  detect_platform
  download_release_assets_by_tag "$GT_AI_OS_OPERATOR_INSTALL_TMPDIR"
  admin_asset="gt-ai-os-admin-${PLATFORM}-${VERSION}.tar.gz"
  ops_asset="gt-ai-os-operator-scripts-${VERSION}.tar.gz"

  step "Verify checksums"
  verify_tarball_checksum "$GT_AI_OS_OPERATOR_INSTALL_TMPDIR" "$admin_asset"
  verify_tarball_checksum "$GT_AI_OS_OPERATOR_INSTALL_TMPDIR" "$ops_asset"

  step "Install gt-ai-os-admin CLI"
  tar -xzf "${GT_AI_OS_OPERATOR_INSTALL_TMPDIR}/${admin_asset}" -C "${GT_AI_OS_OPERATOR_INSTALL_TMPDIR}"
  install -m 0755 "${GT_AI_OS_OPERATOR_INSTALL_TMPDIR}/gt-ai-os-admin" /usr/local/bin/gt-ai-os-admin

  step "Extract operator scripts"
  mkdir -p "${ops_extract}"
  tar -xzf "${GT_AI_OS_OPERATOR_INSTALL_TMPDIR}/${ops_asset}" -C "${ops_extract}"
  ops_root="$(resolve_ops_extract_root "${ops_extract}")"
  CNPG_VERSION="$(cat "${ops_root}/cnpg/VERSION")"
  [[ -f "${ops_root}/cnpg/cnpg-${CNPG_VERSION}.yaml" ]] || die "missing cnpg/cnpg-${CNPG_VERSION}.yaml"
  [[ -f "${ops_root}/install-ai-os.sh" ]] || die "missing install-ai-os.sh"

  persist_operator_scripts_tree "${ops_root}" "${VERSION}" "${OPERATOR_SCRIPTS_DIR}"

  step "Register GitHub auth"
  gt-ai-os-admin auth github --non-interactive --username "${GITHUB_USERNAME}" --token "${GT_AI_OS_GITHUB_TOKEN}"

  step "Starting GT AI OS install (RKE2 bootstrap + deploy — often 20–40 minutes, longer on ARM)"
  cd "${OPERATOR_SCRIPTS_DIR}"
  gt-ai-os-admin install --yes \
    --namespace "${NAMESPACE}" \
    --mode local-dev \
    --version "${VERSION}" \
    --cluster-mode bootstrap \
    --control-panel-public-url "https://${LAN_IP}:3001" \
    --tenant-public-url "https://${LAN_IP}:3002"

  run_validate_and_sign_in
  echo "Upgrades:      sudo bash ${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh upgrade"
}

run_upgrade_interactive() {
  OPERATOR_SCRIPTS_DIR="${OPERATOR_SCRIPTS_DIR:-${GT_AI_OS_OPERATOR_SCRIPTS_DIR:-$DEFAULT_OPERATOR_SCRIPTS_DIR}}"
  [[ -f "${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh" ]] || \
    die "Operator scripts not found at ${OPERATOR_SCRIPTS_DIR}. Run install first."

  VERSION="${VERSION:-${GT_AI_OS_RELEASE_VERSION:-${TO_VERSION:-${GT_AI_OS_UPGRADE_TO_VERSION:-}}}}"
  NAMESPACE="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"

  if [[ -n "$NAMESPACE" ]]; then
    export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"
  fi
  if [[ -n "$VERSION" ]]; then
    export TO_VERSION="$VERSION" GT_AI_OS_UPGRADE_TO_VERSION="$VERSION"
  fi

  step "Launch interactive upgrade"
  info "Running: sudo bash ${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh upgrade"
  sudo bash "${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh" upgrade
}

run_upgrade_non_interactive() {
  setup_admin_env
  VERSION="${VERSION:-${TO_VERSION:-${GT_AI_OS_UPGRADE_TO_VERSION:-}}}"
  [[ -n "$VERSION" ]] || die "Release version is required for non-interactive upgrade"
  NAMESPACE="${NAMESPACE:-$DEFAULT_NAMESPACE}"

  command -v gt-ai-os-admin >/dev/null 2>&1 || die "gt-ai-os-admin not found. Run install first."

  step "Install gt-ai-os-admin for ${VERSION}"
  gt-ai-os-admin release install-admin-cli --version "${VERSION}"

  step "Updating namespace '${NAMESPACE}' to ${VERSION}"
  gt-ai-os-admin update --yes --namespace "${NAMESPACE}" --to "${VERSION}"

  step "Validate upgrade"
  gt-ai-os-admin validate --namespace "${NAMESPACE}"
  gt-ai-os-admin report --namespace "${NAMESPACE}"
  ok "Namespace '${NAMESPACE}' upgraded to ${VERSION}"
}

run_nuke() {
  if [[ "$NUKE_YES" -eq 0 ]]; then
    echo
    echo -e "${RED}${BOLD}WARNING: This will completely remove RKE2 and GT AI OS from this host.${RESET}"
    echo -e "Type ${BOLD}YES${RESET} to confirm:"
    read -r _nuke_confirm
    [[ "$_nuke_confirm" == "YES" ]] || die "Nuke aborted (confirmation not YES)."
  fi

  step "Nuke 1 — Stop RKE2 services"
  systemctl stop rke2-server rke2-agent 2>/dev/null || true
  systemctl disable rke2-server rke2-agent 2>/dev/null || true
  /usr/local/bin/rke2-killall.sh 2>/dev/null || true
  sleep 5
  ok "RKE2 services stopped"

  step "Nuke 2 — Unmount stale Longhorn CSI mounts"
  info "operator build: ${OPERATOR_SCRIPT_ID}"
  unmount_stale_mounts "driver.longhorn.io" "Longhorn CSI"
  unmount_stale_mounts "/var/lib/kubelet" "kubelet"
  ok "CSI mounts cleaned"

  step "Nuke 3 — Remove RKE2 and GT AI OS state"
  [[ -x /usr/local/bin/rke2-uninstall.sh ]] && /usr/local/bin/rke2-uninstall.sh || true
  [[ -x /usr/local/bin/rke2-agent-uninstall.sh ]] && /usr/local/bin/rke2-agent-uninstall.sh || true
  rm -f /usr/local/bin/rke2 /usr/local/bin/rke2-server /usr/local/bin/rke2-agent \
    /usr/local/bin/rke2-killall.sh /usr/local/bin/rke2-uninstall.sh \
    /usr/local/bin/kubectl /usr/local/bin/crictl /usr/local/bin/ctr \
    /usr/local/bin/gt-ai-os-admin /usr/local/bin/helm
  rm -rf /var/lib/kubelet /var/lib/longhorn /var/lib/rancher /etc/rancher \
    /run/k3s /run/flannel /etc/cni /opt/cni /var/lib/cni
  systemctl daemon-reload
  ok "RKE2 binaries and state removed"

  if [[ "$NUKE_CLEAR_AUTH" -eq 1 ]]; then
    step "Clear stored operator auth"
    rm -rf /var/lib/gt-ai-os/admin
    install -d -m 2775 -g sudo /var/lib/gt-ai-os/admin 2>/dev/null || install -d -m 0755 /var/lib/gt-ai-os/admin
    ok "Cleared /var/lib/gt-ai-os/admin"
  fi

  if ! command -v rke2 >/dev/null 2>&1 && ! command -v gt-ai-os-admin >/dev/null 2>&1; then
    ok "binaries gone (good)"
  fi
  ok "Nuke complete — host ready for fresh install"
}

reexec_non_interactive_as_root() {
  exec sudo -E \
    GT_AI_OS_GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN}" \
    GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN}" \
    GITHUB_USERNAME="${GITHUB_USERNAME}" \
    VERSION="${VERSION}" \
    RELEASE_REPO="${RELEASE_REPO}" \
    LAN_IP="${LAN_IP}" \
    GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST="${LAN_IP}" \
    NAMESPACE="${NAMESPACE}" \
    GT_AI_OS_NAMESPACE="${NAMESPACE}" \
    OPERATOR_SCRIPTS_DIR="${OPERATOR_SCRIPTS_DIR}" \
    GT_AI_OS_OPERATOR_SCRIPTS_DIR="${OPERATOR_SCRIPTS_DIR}" \
    GT_AI_OS_CNPG_ROLLOUT_TIMEOUT="${GT_AI_OS_CNPG_ROLLOUT_TIMEOUT:-}" \
    GT_AI_OS_GITHUB_API_BASE_URL="${API_BASE_URL}" \
    "$0" \
    --non-interactive \
    --privileged-reexec \
    --version "$VERSION" \
    --repo "$RELEASE_REPO" \
    --lan-ip "$LAN_IP" \
    --namespace "$NAMESPACE" \
    --github-username "$GITHUB_USERNAME"
}

reexec_upgrade_non_interactive_as_root() {
  exec sudo -E \
    GT_AI_OS_GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}" \
    GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}" \
    GITHUB_USERNAME="${GITHUB_USERNAME:-}" \
    VERSION="${VERSION}" \
    TO_VERSION="${TO_VERSION:-${VERSION}}" \
    GT_AI_OS_UPGRADE_TO_VERSION="${GT_AI_OS_UPGRADE_TO_VERSION:-${VERSION}}" \
    RELEASE_REPO="${RELEASE_REPO}" \
    NAMESPACE="${NAMESPACE}" \
    GT_AI_OS_NAMESPACE="${NAMESPACE}" \
    OPERATOR_SCRIPTS_DIR="${OPERATOR_SCRIPTS_DIR}" \
    GT_AI_OS_OPERATOR_SCRIPTS_DIR="${OPERATOR_SCRIPTS_DIR}" \
    GT_AI_OS_GITHUB_API_BASE_URL="${API_BASE_URL}" \
    "$0" \
    --upgrade-non-interactive \
    --privileged-reexec \
    --version "$VERSION" \
    --repo "$RELEASE_REPO" \
    --namespace "$NAMESPACE" \
    ${GITHUB_USERNAME:+--github-username "$GITHUB_USERNAME"}
}

reexec_nuke_as_root() {
  local script_path
  script_path="$(resolve_script_path)"
  exec sudo -E \
    NUKE_YES="${NUKE_YES}" \
    NUKE_CLEAR_AUTH="${NUKE_CLEAR_AUTH}" \
    "$script_path" \
    --nuke \
    --privileged-reexec \
    ${NUKE_YES:+--yes} \
    ${NUKE_CLEAR_AUTH:+--nuke-clear-auth}
}

parse_args() {
  COMMAND_MODE=""
  PRIVILEGED_REEXEC=0
  NUKE_YES=0
  NUKE_CLEAR_AUTH=0
  VERSION=""
  INSTALL_DIR="$DEFAULT_INTERACTIVE_INSTALL_DIR"
  OPERATOR_SCRIPTS_DIR="${GT_AI_OS_OPERATOR_SCRIPTS_DIR:-$DEFAULT_OPERATOR_SCRIPTS_DIR}"
  RELEASE_REPO="$DEFAULT_RELEASE_REPO"
  LAN_IP="${LAN_IP:-${GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST:-}}"
  NAMESPACE="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"
  GT_AI_OS_GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
  GITHUB_USERNAME="${GITHUB_USERNAME:-}"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --help|-h)
        usage
        exit 0
        ;;
      --interactive)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="interactive"
        shift
        ;;
      --non-interactive)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="non-interactive"
        shift
        ;;
      --validate)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="validate"
        shift
        ;;
      --upgrade-interactive|--update-interactive)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="upgrade-interactive"
        shift
        ;;
      --upgrade-non-interactive|--update-non-interactive)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="upgrade-non-interactive"
        shift
        ;;
      --nuke)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="nuke"
        shift
        ;;
      --privileged-reexec)
        PRIVILEGED_REEXEC=1
        shift
        ;;
      --yes)
        NUKE_YES=1
        shift
        ;;
      --nuke-clear-auth)
        NUKE_CLEAR_AUTH=1
        shift
        ;;
      --version)
        [[ $# -ge 2 ]] || die "--version requires a value"
        VERSION="$2"
        shift 2
        ;;
      --install-dir)
        [[ $# -ge 2 ]] || die "--install-dir requires a value"
        INSTALL_DIR="$2"
        shift 2
        ;;
      --operator-scripts-dir)
        [[ $# -ge 2 ]] || die "--operator-scripts-dir requires a value"
        OPERATOR_SCRIPTS_DIR="$2"
        shift 2
        ;;
      --repo)
        [[ $# -ge 2 ]] || die "--repo requires a value"
        RELEASE_REPO="$2"
        shift 2
        ;;
      --github-token)
        [[ $# -ge 2 ]] || die "--github-token requires a value"
        GT_AI_OS_GITHUB_TOKEN="$2"
        GITHUB_TOKEN="$2"
        shift 2
        ;;
      --github-username)
        [[ $# -ge 2 ]] || die "--github-username requires a value"
        GITHUB_USERNAME="$2"
        shift 2
        ;;
      --lan-ip)
        [[ $# -ge 2 ]] || die "--lan-ip requires a value"
        LAN_IP="$2"
        shift 2
        ;;
      --namespace)
        [[ $# -ge 2 ]] || die "--namespace requires a value"
        NAMESPACE="$2"
        shift 2
        ;;
      *)
        die "Unknown option: $1 (try --help)"
        ;;
    esac
  done
}

main() {
  local arg skip_system_install=0
  for arg in "$@"; do
    [[ "$arg" == "--privileged-reexec" ]] && skip_system_install=1
  done
  if [[ "$skip_system_install" -eq 0 ]]; then
    ensure_operator_system_command
  fi

  parse_args "$@"

  if [[ -z "$COMMAND_MODE" && "$PRIVILEGED_REEXEC" -eq 0 ]]; then
    check_deps
    prompt_command_mode
  fi

  [[ -n "$COMMAND_MODE" ]] || die "No command selected (try --help)"

  case "$COMMAND_MODE" in
    interactive)
      [[ "$PRIVILEGED_REEXEC" -eq 0 ]] || die "--privileged-reexec is internal only"
      VERSION="${VERSION:-$DEFAULT_VERSION_INTERACTIVE}"
      check_deps
      banner
      echo -e "  ${BOLD}Interactive install${RESET} — downloads operator scripts, then starts ${BOLD}install-ai-os.sh${RESET}.\n"
      info "Bootstrap URL: ${DEFAULT_RAW_URL}"
      collect_github_auth
      verify_release_repo_access
      fetch_operator_scripts
      maybe_arm_hint
      run_interactive_installer
      collect_validate_inputs
      run_validate_and_sign_in
      ;;
    non-interactive)
      if [[ "$PRIVILEGED_REEXEC" -eq 0 ]]; then
        check_deps
        banner
        echo -e "  ${BOLD}Non-interactive install${RESET} — full local-dev bootstrap without the wizard.\n"
        collect_github_auth
        verify_release_repo_access
        collect_non_interactive_inputs
        resolve_latest_version_tag
        verify_release_tag_published
        if [[ ${EUID:-0} -ne 0 ]]; then
          reexec_non_interactive_as_root
        fi
      fi
      check_deps_noninteractive
      [[ -n "$VERSION" ]] || die "Release version is required for non-interactive install"
      LAN_IP="$(normalize_lan_ip "${LAN_IP:-}")"
      validate_lan_ip "$LAN_IP"
      NAMESPACE="${NAMESPACE:-$DEFAULT_NAMESPACE}"
      GT_AI_OS_GITHUB_TOKEN="${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
      [[ -n "$GT_AI_OS_GITHUB_TOKEN" && -n "$GITHUB_USERNAME" ]] || collect_github_auth
      verify_release_repo_access
      resolve_latest_version_tag
      verify_release_tag_published
      run_non_interactive_install
      ;;
    validate)
      [[ "$PRIVILEGED_REEXEC" -eq 0 ]] || die "--privileged-reexec is internal only"
      check_deps
      banner
      echo -e "  ${BOLD}Validate${RESET} — post-install checks, bootstrap credentials, and login endpoints.\n"
      collect_validate_inputs
      run_validate_and_sign_in
      ;;
    upgrade-interactive)
      [[ "$PRIVILEGED_REEXEC" -eq 0 ]] || die "--privileged-reexec is internal only"
      check_deps
      banner
      echo -e "  ${BOLD}Interactive upgrade${RESET} — runs ${BOLD}manage-ai-os.sh upgrade${RESET}.\n"
      run_upgrade_interactive
      ;;
    upgrade-non-interactive)
      if [[ "$PRIVILEGED_REEXEC" -eq 0 ]]; then
        check_deps
        banner
        echo -e "  ${BOLD}Non-interactive upgrade${RESET} — admin CLI refresh, update, validate.\n"
        ensure_github_auth_for_upgrade
        collect_upgrade_non_interactive_inputs
        if [[ ${EUID:-0} -ne 0 ]]; then
          reexec_upgrade_non_interactive_as_root
        fi
      fi
      check_deps_noninteractive
      run_upgrade_non_interactive
      ;;
    nuke)
      if [[ "$PRIVILEGED_REEXEC" -eq 0 && ${EUID:-0} -ne 0 ]]; then
        reexec_nuke_as_root
      fi
      [[ "$PRIVILEGED_REEXEC" -eq 1 || ${EUID:-0} -eq 0 ]] || die "Nuke must run as root"
      install_operator_system_command
      check_deps_noninteractive
      banner
      echo -e "  ${BOLD}Nuke${RESET} — full host reset for a fresh install.\n"
      run_nuke
      ;;
    *)
      die "Unknown command mode: ${COMMAND_MODE}"
      ;;
  esac
}

main "$@"
