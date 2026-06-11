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

DEFAULT_RAW_URL="https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/operator-latest/operator/gt-ai-os-operator.sh"
OPERATOR_SCRIPT_ID="gt-ai-os-operator-2026-05-27-limited-tty"
OPERATOR_SYSTEM_CMD="/usr/local/bin/gt-ai-os-operator"
DEFAULT_INTERACTIVE_INSTALL_DIR="${GT_AI_OS_INSTALL_DIR:-${HOME}/gt-ai-os-install}"
DEFAULT_OPERATOR_SCRIPTS_DIR="/var/lib/gt-ai-os/operator-scripts"
DEFAULT_RELEASE_REPO="GT-Edge-AI-Internal/gt-ai-os-release"
DEFAULT_NAMESPACE="gt-ai-os-prod"
DEFAULT_GT_AI_OS_KUBECONFIG="/etc/rancher/rke2/rke2.yaml"
GT_AI_OS_OPERATOR_OPS_DIR="/var/lib/gt-ai-os/operator-ops"
DEFAULT_OPS_DASHBOARD_SESSION="gt-ai-os-ops"
RKE2_BIN_DIR="/var/lib/rancher/rke2/bin"
DEFAULT_VERSION_INTERACTIVE="latest"
API_BASE_URL="${GT_AI_OS_GITHUB_API_BASE_URL:-https://api.github.com}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; RESET='\033[0m'

COMMAND_MODE=""
PRIVILEGED_REEXEC=0
OPS_DASHBOARD_REEXEC=0
NUKE_YES=0
NUKE_CLEAR_AUTH=0
GT_AI_OS_OPERATOR_INSTALL_TMPDIR=""
GT_AI_OS_OPERATOR_OPS_DASHBOARD="${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}"

banner() {
  if [[ -t 1 ]]; then
    clear 2>/dev/null || true
  fi
  echo -e "${CYAN}${BOLD}"
  echo "  ╔══════════════════════════════════════════════╗"
  echo "  ║     GT AI OS  —  Operator CLI                ║"
  echo "  ╚══════════════════════════════════════════════╝"
  echo -e "${RESET}"
}
operator_publish_stage() {
  local msg="$1"
  [[ -n "${GT_AI_OS_OPERATOR_STAGE_FILE:-}" ]] || return 0
  local stage_dir
  stage_dir="$(dirname "${GT_AI_OS_OPERATOR_STAGE_FILE}")"
  mkdir -p "${stage_dir}" 2>/dev/null || return 0
  {
    printf '%s\n' "$msg"
    date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true
  } > "${GT_AI_OS_OPERATOR_STAGE_FILE}.tmp" 2>/dev/null \
    && mv -f "${GT_AI_OS_OPERATOR_STAGE_FILE}.tmp" "${GT_AI_OS_OPERATOR_STAGE_FILE}" 2>/dev/null \
    || true
  if [[ -n "${GT_AI_OS_OPERATOR_STAGE_LOG:-}" ]]; then
    printf '%s  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)" "$msg" \
      >> "${GT_AI_OS_OPERATOR_STAGE_LOG}" 2>/dev/null || true
  fi
}

step() {
  operator_publish_stage "$*"
  echo -e "\n${BOLD}${CYAN}▶  $*${RESET}"
}
ok()   { echo -e "  ${GREEN}✔  $*${RESET}"; }
warn() { echo -e "  ${YELLOW}⚠  $*${RESET}"; }
info() { echo -e "  ${DIM}    $*${RESET}"; }
die() {
  echo -e "\n${RED}${BOLD}✖  ERROR: $*${RESET}\n" >&2
  operator_publish_stage "FAILED: $*"
  exit 1
}

ops_dashboard_help_text() {
  cat <<EOF
GT AI OS ops dashboard — controls (work from either pane, no Ctrl-b prefix)

  State log
    s   summary (stage steps)
    d   detailed (full install/update output)

  Cluster pods
    n   GT namespace (default)
    k   kube-system (Kubernetes server pods)
    a   all namespaces

  Other
    h   show this help
    Scroll log history: Ctrl-b then [   (q to exit scroll)
    Detach (install keeps running): Ctrl-b d
    Reattach: tmux attach -t ${DEFAULT_OPS_DASHBOARD_SESSION}
EOF
}

ops_dashboard_tty_lines() {
  local lines=24
  if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
    lines="$(tput lines 2>/dev/null)" || lines=24
  fi
  [[ -z "$lines" || "$lines" -lt 10 ]] && lines=24
  printf '%s' "$lines"
}

ops_dashboard_render_header() {
  local title="$1" controls="$2" status="${3:-}"
  if [[ -t 1 ]]; then
    printf '\033[H\033[J'
  fi
  echo -e "${CYAN}${BOLD}${title}${RESET}${status}"
  echo -e "${DIM}${controls}${RESET}"
  echo -e "${DIM}$(printf '%.0s─' {1..76})${RESET}"
}

ops_dashboard_install_tmux_keys() {
  local session="$1" ops_dir="$2"
  local help_file="${ops_dir}/dashboard-help.txt"
  local scope_setter="${ops_dir}/set-cluster-scope.sh"
  local view_setter="${ops_dir}/set-left-view-mode.sh"
  ops_dashboard_help_text > "$help_file" 2>/dev/null || true
  cat > "$scope_setter" <<EOF
#!/usr/bin/env bash
scope="\${1:-namespace}"
target='${ops_dir}/cluster-view.scope'
if printf '%s\\n' "\$scope" > "\$target" 2>/dev/null; then exit 0; fi
printf '%s\\n' "\$scope" | sudo tee "\$target" >/dev/null
sudo chmod g+rw "\$target" 2>/dev/null || true
EOF
  cat > "$view_setter" <<EOF
#!/usr/bin/env bash
mode="\${1:-summary}"
target='${ops_dir}/left-view.mode'
if printf '%s\\n' "\$mode" > "\$target" 2>/dev/null; then exit 0; fi
printf '%s\\n' "\$mode" | sudo tee "\$target" >/dev/null
sudo chmod g+rw "\$target" 2>/dev/null || true
EOF
  chmod 755 "$scope_setter" "$view_setter" 2>/dev/null || true
  tmux bind-key -n s run-shell "'${view_setter}' summary" 2>/dev/null || true
  tmux bind-key -n d run-shell "'${view_setter}' detailed" 2>/dev/null || true
  tmux bind-key -n n run-shell "'${scope_setter}' namespace" 2>/dev/null || true
  tmux bind-key -n k run-shell "'${scope_setter}' kube-system" 2>/dev/null || true
  tmux bind-key -n a run-shell "'${scope_setter}' all" 2>/dev/null || true
  if tmux display-popup -h >/dev/null 2>&1; then
    tmux bind-key -n h display-popup -E -h 22 -w 78 -t "$session" "cat '${help_file}'; echo; read -r -p 'Press Enter to close help...' _" 2>/dev/null || true
  else
    tmux bind-key -n h run-shell "tmux display-message -t '${session}' \"\$(cat '${help_file}')\"" 2>/dev/null || true
  fi
}

ops_dashboard_kubectl_pods() {
  local scope="$1" ns="$2" max_lines="$3"
  local -a args=()
  case "$scope" in
    kube-system) args=(-n kube-system) ;;
    all) args=(-A) ;;
    *)
      if [[ -n "$ns" ]]; then
        args=(-n "$ns")
      else
        args=(-A)
      fi
      ;;
  esac
  if ! ops_cluster_api_ready; then
    echo "Waiting for Kubernetes API..."
    return 0
  fi
  kubectl get pods "${args[@]}" -o wide 2>&1 | tail -n "$max_lines"
}

ops_dashboard_repair_ops_dir_permissions() {
  local ops_dir="$1" run_group="${2:-}"
  [[ -d "$ops_dir" ]] || return 1
  [[ -n "$run_group" ]] || run_group="$(id -gn 2>/dev/null || true)"

  if [[ ${EUID:-0} -eq 0 ]]; then
    chmod 2775 "$ops_dir" 2>/dev/null || chmod 0775 "$ops_dir" 2>/dev/null || true
    if [[ -n "${SUDO_USER:-}" ]] && id -u "$SUDO_USER" &>/dev/null; then
      run_group="$(id -gn "$SUDO_USER" 2>/dev/null || echo "$run_group")"
      chown root:"$run_group" "$ops_dir" 2>/dev/null || true
    fi
    find "$ops_dir" -maxdepth 1 -type f -exec chmod g+rw {} + 2>/dev/null || true
    return 0
  fi

  sudo chmod 2775 "$ops_dir" 2>/dev/null \
    || sudo chmod 0775 "$ops_dir" 2>/dev/null || true
  if [[ -n "$run_group" ]]; then
    sudo chown root:"$run_group" "$ops_dir" 2>/dev/null || true
    sudo chgrp -R "$run_group" "$ops_dir" 2>/dev/null || true
  fi
  sudo find "$ops_dir" -maxdepth 1 -type f -exec chmod g+rw {} + 2>/dev/null || true
  return 0
}

ops_dashboard_write_state_file() {
  local path="$1" value="$2"
  [[ -n "$path" ]] || return 1
  if printf '%s\n' "$value" > "$path" 2>/dev/null; then
    return 0
  fi
  if [[ ${EUID:-0} -ne 0 ]]; then
    printf '%s\n' "$value" | sudo tee "$path" >/dev/null 2>&1 && {
      sudo chmod g+rw "$path" 2>/dev/null || true
      return 0
    }
    sudo rm -f "$path" 2>/dev/null || true
    printf '%s\n' "$value" | sudo tee "$path" >/dev/null 2>&1 && {
      sudo chmod 0664 "$path" 2>/dev/null || true
      [[ -n "$(id -gn 2>/dev/null || true)" ]] && sudo chgrp "$(id -gn)" "$path" 2>/dev/null || true
      return 0
    }
  fi
  return 1
}

ensure_operator_ops_dir() {
  local lib_dir="/var/lib/gt-ai-os"
  local ops_dir="/var/lib/gt-ai-os/operator-ops"
  local run_group=""
  local user_ops_dir="${HOME}/.local/state/gt-ai-os/operator-ops"

  if [[ ${EUID:-0} -eq 0 ]]; then
    install -d -m 0755 "$lib_dir"
    install -d -m 0775 "$ops_dir"
    run_group=""
    if [[ -n "${SUDO_USER:-}" ]] && id -u "$SUDO_USER" &>/dev/null; then
      run_group="$(id -gn "$SUDO_USER" 2>/dev/null || true)"
    fi
    ops_dashboard_repair_ops_dir_permissions "$ops_dir" "$run_group"
    GT_AI_OS_OPERATOR_OPS_DIR="$ops_dir"
    return 0
  fi

  run_group="$(id -gn 2>/dev/null || true)"
  if [[ -d "$ops_dir" ]]; then
    ops_dashboard_repair_ops_dir_permissions "$ops_dir" "$run_group"
    if ops_dashboard_write_state_file "${ops_dir}/.write-test.$$" "ok"; then
      rm -f "${ops_dir}/.write-test.$$" 2>/dev/null || sudo rm -f "${ops_dir}/.write-test.$$" 2>/dev/null || true
      GT_AI_OS_OPERATOR_OPS_DIR="$ops_dir"
      return 0
    fi
    rm -f "${ops_dir}/.write-test.$$" 2>/dev/null || sudo rm -f "${ops_dir}/.write-test.$$" 2>/dev/null || true
  fi

  GT_AI_OS_OPERATOR_OPS_DIR="$user_ops_dir"
  mkdir -p "$GT_AI_OS_OPERATOR_OPS_DIR" 2>/dev/null \
    || die "Cannot create operator state directory under ${GT_AI_OS_OPERATOR_OPS_DIR}"
}

ops_dashboard_init_cluster_scope() {
  local default="${1:-namespace}"
  ensure_operator_ops_dir
  ops_dashboard_paths
  if [[ ! -f "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" ]]; then
    ops_dashboard_write_state_file "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" "$default" \
      || die "Cannot write ${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}"
  fi
}

ops_dashboard_init_left_view_mode() {
  local default="${1:-summary}"
  ensure_operator_ops_dir
  ops_dashboard_paths
  if [[ ! -f "${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}" ]]; then
    ops_dashboard_write_state_file "${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}" "$default" \
      || die "Cannot write ${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}"
  fi
}

# New install/update session only — archive prior run logs; never touch scope/view prefs.
ops_dashboard_begin_new_work_session() {
  local ts archive_dir
  ensure_operator_ops_dir
  ops_dashboard_paths
  archive_dir="${GT_AI_OS_OPERATOR_OPS_DIR}/archive"
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$archive_dir" 2>/dev/null || true
  local f base
  for f in stage.log work.log stage.txt work.exit work.pid; do
    base="${GT_AI_OS_OPERATOR_OPS_DIR}/${f}"
    [[ -e "$base" ]] || continue
    mv "$base" "${archive_dir}/${f}.${ts}" 2>/dev/null || true
  done
  : > "${GT_AI_OS_OPERATOR_STAGE_LOG}" 2>/dev/null || true
  : > "${GT_AI_OS_OPERATOR_WORK_LOG}" 2>/dev/null || true
  rm -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" "${GT_AI_OS_OPERATOR_WORK_EXIT}" 2>/dev/null || true
  ops_dashboard_set_left_view_mode "summary"
  ops_dashboard_init_cluster_scope "namespace"
}

ops_dashboard_set_cluster_scope() {
  local scope="$1"
  ensure_operator_ops_dir
  ops_dashboard_paths
  ops_dashboard_write_state_file "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" "$scope" \
    || die "Cannot write ${GT_AI_OS_OPERATOR_CLUSTER_SCOPE} (try: sudo chmod -R g+rw ${GT_AI_OS_OPERATOR_OPS_DIR})"
}

ops_dashboard_set_left_view_mode() {
  local mode="$1"
  ensure_operator_ops_dir
  ops_dashboard_paths
  ops_dashboard_write_state_file "${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}" "$mode" \
    || die "Cannot write ${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}"
}

ops_dashboard_paths() {
  ensure_operator_ops_dir
  mkdir -p "${GT_AI_OS_OPERATOR_OPS_DIR}" 2>/dev/null || true
  GT_AI_OS_OPERATOR_STAGE_FILE="${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt"
  GT_AI_OS_OPERATOR_STAGE_LOG="${GT_AI_OS_OPERATOR_OPS_DIR}/stage.log"
  GT_AI_OS_OPERATOR_WORK_LOG="${GT_AI_OS_OPERATOR_OPS_DIR}/work.log"
  GT_AI_OS_OPERATOR_WORK_EXIT="${GT_AI_OS_OPERATOR_OPS_DIR}/work.exit"
  GT_AI_OS_OPERATOR_LEFT_VIEW_MODE="${GT_AI_OS_OPERATOR_OPS_DIR}/left-view.mode"
  GT_AI_OS_OPERATOR_CLUSTER_SCOPE="${GT_AI_OS_OPERATOR_OPS_DIR}/cluster-view.scope"
  export GT_AI_OS_OPERATOR_STAGE_FILE GT_AI_OS_OPERATOR_STAGE_LOG GT_AI_OS_OPERATOR_WORK_LOG
  export GT_AI_OS_OPERATOR_WORK_EXIT GT_AI_OS_OPERATOR_LEFT_VIEW_MODE GT_AI_OS_OPERATOR_CLUSTER_SCOPE
}

ops_dashboard_work_exit_code() {
  local rc=1
  if [[ -f "${GT_AI_OS_OPERATOR_WORK_EXIT}" ]]; then
    rc="$(tr -dc '0-9' < "${GT_AI_OS_OPERATOR_WORK_EXIT}" 2>/dev/null || echo 1)"
  fi
  [[ -n "$rc" ]] || rc=1
  printf '%s' "$rc"
}

ops_dashboard_work_still_running() {
  local wp=""
  [[ -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" ]] || return 1
  wp="$(cat "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" 2>/dev/null || true)"
  [[ -n "$wp" ]] && kill -0 "$wp" 2>/dev/null
}

ops_dashboard_attach_until_work_done() {
  local session="$1" attach_pid="" wp=""
  tmux attach-session -t "$session" 2>/dev/null &
  attach_pid=$!
  while kill -0 "$attach_pid" 2>/dev/null; do
    if [[ -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" ]]; then
      wp="$(cat "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" 2>/dev/null || true)"
      if [[ -n "$wp" ]] && ! kill -0 "$wp" 2>/dev/null; then
        sleep 1
        tmux display-message -t "$session" -d 2000 "Install/update finished — closing dashboard..." 2>/dev/null || true
        sleep 1
        tmux kill-session -t "$session" 2>/dev/null || true
        wait "$attach_pid" 2>/dev/null || true
        return 0
      fi
    fi
    sleep 1
  done
  wait "$attach_pid" 2>/dev/null || true
  return 0
}

ops_dashboard_present_post_install_results() {
  local rc
  rc="$(ops_dashboard_work_exit_code)"
  echo
  if [[ "$rc" -eq 0 ]]; then
    ok "Install/update finished successfully"
    setup_admin_env 2>/dev/null || true
    case "${COMMAND_MODE:-}" in
      non-interactive)
        run_validate_and_sign_in
        echo "Upgrades:      sudo bash ${OPERATOR_SCRIPTS_DIR:-${GT_AI_OS_OPERATOR_SCRIPTS_DIR:-$DEFAULT_OPERATOR_SCRIPTS_DIR}}/manage-ai-os.sh upgrade"
        ;;
      interactive)
        collect_validate_inputs
        run_validate_and_sign_in
        ;;
      upgrade-non-interactive)
        command -v gt-ai-os-admin >/dev/null 2>&1 || die "gt-ai-os-admin not found after upgrade."
        step "Validate upgrade"
        run_admin_cli validate --namespace "${NAMESPACE}"
        run_admin_cli report --namespace "${NAMESPACE}"
        ok "Namespace '${NAMESPACE}' upgraded to ${VERSION}"
        ;;
      upgrade-interactive)
        command -v gt-ai-os-admin >/dev/null 2>&1 || die "gt-ai-os-admin not found after upgrade."
        step "Validate upgrade"
        run_admin_cli validate --namespace "${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"
        run_admin_cli report --namespace "${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"
        ok "Upgrade complete"
        ;;
      *)
        collect_validate_inputs
        run_validate_and_sign_in
        ;;
    esac
    return 0
  fi
  warn "Install/update failed (exit ${rc})"
  info "Detailed log: ${GT_AI_OS_OPERATOR_WORK_LOG}"
  if [[ -s "${GT_AI_OS_OPERATOR_WORK_LOG}" ]]; then
    echo
    tail -n 40 "${GT_AI_OS_OPERATOR_WORK_LOG}" 2>/dev/null || true
  fi
  return "$rc"
}

write_ops_work_runner_script() {
  local runner="$1" work_body="$2" background="${3:-0}"
  local help_text
  help_text="$(ops_dashboard_help_text)"
  mkdir -p "${GT_AI_OS_OPERATOR_OPS_DIR}" 2>/dev/null || true
  cat > "$runner" <<EOF
#!/usr/bin/env bash
set +e
set +o pipefail
export GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD=1
export GT_AI_OS_OPERATOR_OPS_DIR='${GT_AI_OS_OPERATOR_OPS_DIR}'
export GT_AI_OS_OPERATOR_STAGE_FILE='${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt'
export GT_AI_OS_OPERATOR_STAGE_LOG='${GT_AI_OS_OPERATOR_OPS_DIR}/stage.log'
export GT_AI_OS_OPERATOR_WORK_LOG='${GT_AI_OS_OPERATOR_OPS_DIR}/work.log'
export NAMESPACE='${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}'
export GT_AI_OS_NAMESPACE='${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}'
export VERSION='${VERSION:-}'
export RELEASE_REPO='${RELEASE_REPO}'
export LAN_IP='${LAN_IP:-}'
export GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST='${LAN_IP:-${GT_AI_OS_LOCAL_EDGE_PUBLIC_HOST:-}}'
export GITHUB_USERNAME='${GITHUB_USERNAME:-}'
export GT_AI_OS_GITHUB_TOKEN='${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}'
export GITHUB_TOKEN='${GT_AI_OS_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}'
export OPERATOR_SCRIPTS_DIR='${OPERATOR_SCRIPTS_DIR:-}'
export GT_AI_OS_OPERATOR_SCRIPTS_DIR='${OPERATOR_SCRIPTS_DIR:-${GT_AI_OS_OPERATOR_SCRIPTS_DIR:-}}'
RED='${RED}'; GREEN='${GREEN}'; YELLOW='${YELLOW}'
CYAN='${CYAN}'; BOLD='${BOLD}'; DIM='${DIM}'; RESET='${RESET}'
exec >> "${GT_AI_OS_OPERATOR_OPS_DIR}/work.log" 2>&1
__ops_rc=0
${work_body}
__ops_rc=\$?
if [[ \$__ops_rc -eq 0 ]]; then
  echo -e "\\n\${GREEN}\${BOLD}Install/update finished successfully.\${RESET}"
  printf '%s\\n' "Complete" > "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt.tmp" 2>/dev/null \\
    && mv -f "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt.tmp" "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt" 2>/dev/null || true
  printf '%s  %s\\n' "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" "Complete" >> "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.log" 2>/dev/null || true
else
  echo -e "\\n\${RED}\${BOLD}Install/update failed (exit \$__ops_rc).\${RESET}"
  printf '%s\\n' "FAILED (exit \$__ops_rc)" > "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt.tmp" 2>/dev/null \\
    && mv -f "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt.tmp" "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt" 2>/dev/null || true
  printf '%s  %s\\n' "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" "FAILED (exit \$__ops_rc)" >> "${GT_AI_OS_OPERATOR_OPS_DIR}/stage.log" 2>/dev/null || true
fi
  printf '%s\\n' "\$__ops_rc" > "${GT_AI_OS_OPERATOR_OPS_DIR}/work.exit" 2>/dev/null || true
  rm -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" 2>/dev/null || true
if [[ "${background}" != "1" ]]; then
  echo
  cat <<'OPS_HELP'
${help_text}
OPS_HELP
  echo
  echo "Press s/d in the left pane for summary vs detailed output. Scroll with Ctrl-b [."
  exec bash --noprofile --norc
fi
exit "\$__ops_rc"
EOF
  chmod +x "$runner"
}

k9s_linux_asset_fragment() {
  case "$(uname -m)" in
    x86_64|amd64) printf '%s\n' 'Linux_amd64' ;;
    aarch64|arm64) printf '%s\n' 'Linux_arm64' ;;
    *) die "unsupported architecture for k9s: $(uname -m)" ;;
  esac
}

ensure_k9s_installed() {
  if command -v k9s >/dev/null 2>&1; then
    return 0
  fi
  local fragment url
  fragment="$(k9s_linux_asset_fragment)"
  url="$(curl -fsSL https://api.github.com/repos/derailed/k9s/releases/latest \
    | python3 -c "
import json,sys
frag=sys.argv[1]
d=json.load(sys.stdin)
for a in d.get('assets',[]):
    if frag in a['name'] and a['name'].endswith('.tar.gz'):
        print(a['browser_download_url']); break
" "$fragment" 2>/dev/null || true)"
  if [[ -z "${url:-}" ]]; then
    warn "Could not resolve k9s download URL"
    return 1
  fi
  if [[ ${EUID:-0} -eq 0 ]]; then
    curl -fsSL "$url" | tar -xzf - -C /usr/local/bin k9s 2>/dev/null \
      && chmod +x /usr/local/bin/k9s \
      && ok "k9s installed" \
      && return 0
  elif sudo curl -fsSL "$url" | sudo tar -xzf - -C /usr/local/bin k9s 2>/dev/null \
    && sudo chmod +x /usr/local/bin/k9s; then
    ok "k9s installed"
    return 0
  fi
  warn "Could not install k9s"
  return 1
}

gt_ai_os_cluster_env() {
  export KUBECONFIG="${KUBECONFIG:-${DEFAULT_GT_AI_OS_KUBECONFIG}}"
  export PATH="${RKE2_BIN_DIR}:/usr/local/bin:${PATH}"
}

write_gt_ai_os_k9s_config() {
  local config_dir="/var/lib/gt-ai-os/k9s"
  if [[ ${EUID:-0} -eq 0 ]]; then
    install -d -m 0755 "$config_dir"
  else
    sudo install -d -m 0755 "$config_dir" 2>/dev/null || mkdir -p "$config_dir" 2>/dev/null || true
  fi
  local config_path="${config_dir}/config.yaml"
  if [[ ${EUID:-0} -eq 0 ]]; then
    cat > "$config_path" <<'EOF'
k9s:
  refreshRate: 2
  ui:
    enableMouse: false
  view:
    active: pods
EOF
  else
    sudo tee "$config_path" >/dev/null <<'EOF' || return 0
k9s:
  refreshRate: 2
  ui:
    enableMouse: false
  view:
    active: pods
EOF
  fi
  export K9S_CONFIG_DIR="$config_dir"
}

run_gt_ai_os_k9s() {
  gt_ai_os_cluster_env
  write_gt_ai_os_k9s_config
  ensure_k9s_installed || die "k9s is not installed and could not be downloaded"
  local ns="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-$DEFAULT_NAMESPACE}}"
  if [[ -t 0 && -z "${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}" ]]; then
    step "Cluster pod view"
    ask NAMESPACE "Kubernetes namespace" "$DEFAULT_NAMESPACE"
    export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"
    ns="$NAMESPACE"
  fi
  ops_dashboard_init_cluster_scope "namespace"
  run_interactive_k9s_loop "$ns"
}

ops_cluster_api_ready() {
  gt_ai_os_cluster_env
  kubectl cluster-info >/dev/null 2>&1
}

ops_cluster_scope_label() {
  local scope="$1" ns="$2"
  case "$scope" in
    kube-system) printf '%s' "kube-system (Kubernetes server pods)" ;;
    all) printf '%s' "all namespaces" ;;
    *) printf '%s' "namespace ${ns}" ;;
  esac
}

ops_k9s_launch_for_scope() {
  local scope="$1" ns="$2"
  gt_ai_os_cluster_env
  write_gt_ai_os_k9s_config
  local -a args=()
  case "$scope" in
    kube-system) args+=(-n kube-system) ;;
    all) args+=(-A) ;;
    *)
      [[ -n "$ns" ]] && args+=(-n "$ns")
      ;;
  esac
  if k9s "${args[@]}" --command pods 2>/dev/null; then
    return 0
  fi
  warn "k9s unavailable — kubectl pods snapshot"
  case "$scope" in
    kube-system) kubectl get pods -n kube-system -o wide ;;
    all) kubectl get pods -A -o wide ;;
    *) kubectl get pods -n "$ns" -o wide 2>/dev/null || kubectl get pods -A -o wide ;;
  esac
  echo
  read -r -p "Press Enter to return to scope controls..." _
}

run_interactive_k9s_loop() {
  local ns="${1:-${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}}"
  ensure_operator_ops_dir
  ops_dashboard_paths
  ensure_k9s_installed || die "k9s is not installed and could not be downloaded"
  ops_dashboard_init_cluster_scope "namespace"

  while true; do
    local scope
    scope="$(cat "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" 2>/dev/null || echo namespace)"
    if [[ -t 1 ]]; then
      clear 2>/dev/null || true
    fi
    echo -e "${CYAN}${BOLD}GT AI OS — cluster pods (k9s)${RESET}"
    echo -e "${DIM}Scope: $(ops_cluster_scope_label "$scope" "$ns")${RESET}"
    echo -e "${DIM}n=namespace  k=kube-system  a=all${RESET}"
    echo
    if ! ops_cluster_api_ready; then
      echo "Waiting for Kubernetes API..."
      read -t 3 -n 1 key 2>/dev/null || true
      case "${key:-}" in
        n|N) ops_dashboard_set_cluster_scope "namespace" ;;
        k|K) ops_dashboard_set_cluster_scope "kube-system" ;;
        a|A) ops_dashboard_set_cluster_scope "all" ;;
      esac
      continue
    fi
    read -t 5 -n 1 key 2>/dev/null || true
    case "${key:-}" in
      n|N) ops_dashboard_set_cluster_scope "namespace"; scope=namespace ;;
      k|K) ops_dashboard_set_cluster_scope "kube-system"; scope=kube-system ;;
      a|A) ops_dashboard_set_cluster_scope "all"; scope=all ;;
    esac
    scope="$(cat "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" 2>/dev/null || echo namespace)"
    ops_k9s_launch_for_scope "$scope" "$ns"
    if [[ -t 1 ]]; then
      clear 2>/dev/null || true
    fi
    echo -e "${CYAN}${BOLD}Change pod scope${RESET}"
    echo "  n) GT namespace (${ns:-default})"
    echo "  k) kube-system (Kubernetes server pods)"
    echo "  a) all namespaces"
    echo
    local choice=""
    read -r -p "Scope [n/k/a]: " choice
    case "$choice" in
      k|K|kube-system) ops_dashboard_set_cluster_scope "kube-system" ;;
      a|A|all) ops_dashboard_set_cluster_scope "all" ;;
      n|N|namespace|"") ops_dashboard_set_cluster_scope "namespace" ;;
      *) warn "Unknown scope: ${choice}" ;;
    esac
  done
}

run_ops_k9s_pane() {
  local ns="${1:-${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}}"
  local refresh_secs=3 lines body_lines scope scope_label
  ops_dashboard_paths
  gt_ai_os_cluster_env
  ops_dashboard_init_cluster_scope "namespace"

  while true; do
    scope="$(cat "${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}" 2>/dev/null || echo namespace)"
    scope_label="$(ops_cluster_scope_label "$scope" "$ns")"
    lines="$(ops_dashboard_tty_lines)"
    body_lines=$((lines - 4))
    [[ "$body_lines" -lt 3 ]] && body_lines=3
    ops_dashboard_render_header \
      "GT AI OS — cluster pods" \
      "n=GT namespace  k=kube-system  a=all  ·  Scope: ${scope_label}" \
      ""
    ops_dashboard_kubectl_pods "$scope" "$ns" "$body_lines"
    sleep "$refresh_secs"
  done
}

run_ops_state_log_pane() {
  local refresh_secs=2 lines body_lines mode work_done=""
  ops_dashboard_paths
  mkdir -p "${GT_AI_OS_OPERATOR_OPS_DIR}" 2>/dev/null || true
  touch "${GT_AI_OS_OPERATOR_STAGE_LOG}" "${GT_AI_OS_OPERATOR_WORK_LOG}" 2>/dev/null || true
  ops_dashboard_init_left_view_mode "summary"

  while true; do
    mode="$(cat "${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}" 2>/dev/null || echo summary)"
    work_done=""
    if [[ -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" ]]; then
      local work_pid
      work_pid="$(cat "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" 2>/dev/null || true)"
      if [[ -n "$work_pid" ]] && ! kill -0 "$work_pid" 2>/dev/null; then
        work_done="  ${DIM}(install/update finished — scroll with Ctrl-b [)${RESET}"
      fi
    fi
    lines="$(ops_dashboard_tty_lines)"
    body_lines=$((lines - 4))
    [[ "$body_lines" -lt 3 ]] && body_lines=3
    ops_dashboard_render_header \
      "GT AI OS — state log" \
      "s=summary  d=detailed  n=GT namespace  k=kube-system  a=all  h=help" \
      "  ${DIM}[${mode}]${work_done}${RESET}"
    case "$mode" in
      detailed|detail|d)
        if [[ -s "${GT_AI_OS_OPERATOR_WORK_LOG}" ]]; then
          tail -n "$body_lines" "${GT_AI_OS_OPERATOR_WORK_LOG}" 2>/dev/null
        else
          echo "(waiting for install/update output...)"
        fi
        ;;
      *)
        if [[ -s "${GT_AI_OS_OPERATOR_STAGE_LOG}" ]]; then
          tail -n "$body_lines" "${GT_AI_OS_OPERATOR_STAGE_LOG}" 2>/dev/null
        elif [[ -s "${GT_AI_OS_OPERATOR_STAGE_FILE}" ]]; then
          tail -n "$body_lines" "${GT_AI_OS_OPERATOR_STAGE_FILE}" 2>/dev/null
        else
          echo "(waiting for install/update steps...)"
        fi
        ;;
    esac
    sleep "$refresh_secs"
  done
}

run_ops_stage_pane() {
  run_ops_state_log_pane
}

ensure_tmux_for_ops_dashboard() {
  command -v tmux >/dev/null 2>&1 && return 0
  [[ ${EUID:-0} -eq 0 ]] || return 1
  apt-get update -qq
  apt-get install -y -qq tmux
  command -v tmux >/dev/null 2>&1
}

# umount can block indefinitely on busy CSI mounts; never stall nuke.
umount_with_timeout() {
  local mountpoint="$1" secs="${2:-20}"
  local rc=0
  if command -v timeout >/dev/null 2>&1; then
    timeout "$secs" umount -f -l "$mountpoint" 2>/dev/null
    rc=$?
  else
    umount -f -l "$mountpoint" 2>/dev/null &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null && [[ "$waited" -lt "$secs" ]]; do
      sleep 1
      waited=$((waited + 1))
    done
    if kill -0 "$pid" 2>/dev/null; then
      kill -9 "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
      rc=124
    else
      wait "$pid" 2>/dev/null || true
      rc=$?
    fi
  fi
  return "$rc"
}

ops_dashboard_sanitize_dimension() {
  local raw="${1:-}" default="$2" min="$3" max="$4"
  local digits="${raw//[^0-9]/}"
  if [[ -z "$digits" ]]; then
    printf '%s' "$default"
    return 0
  fi
  if (( digits < min )); then
    printf '%s' "$default"
    return 0
  fi
  if (( digits > max )); then
    printf '%s' "$max"
    return 0
  fi
  printf '%s' "$digits"
}

ops_dashboard_session_geometry() {
  local w h rows cols
  w="$(ops_dashboard_sanitize_dimension "${COLUMNS:-}" 120 80 512)"
  h="$(ops_dashboard_sanitize_dimension "${LINES:-}" 40 24 256)"
  if command -v stty >/dev/null 2>&1; then
    if read -r rows cols < <(stty size 2>/dev/null); then
      if [[ -n "${cols:-}" && -n "${rows:-}" ]]; then
        w="$(ops_dashboard_sanitize_dimension "$cols" "$w" 80 512)"
        h="$(ops_dashboard_sanitize_dimension "$rows" "$h" 24 256)"
      fi
    fi
  fi
  printf '%s %s' "$w" "$h"
}

ops_dashboard_split_right_pane() {
  local session="$1" k9s_cmd="$2" err=""
  local pane_env="export GT_AI_OS_OPERATOR_OPS_DIR='${GT_AI_OS_OPERATOR_OPS_DIR}' NAMESPACE='${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}' GT_AI_OS_NAMESPACE='${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}' GT_AI_OS_OPERATOR_CLUSTER_SCOPE='${GT_AI_OS_OPERATOR_CLUSTER_SCOPE}'; exec ${k9s_cmd}"
  # tmux 3.4 (Ubuntu): -p prints "size missing"; prefer -l with percent, then plain split, then second window.
  err="$(tmux split-window -h -l '55%' -t "${session}:0" bash -lc "$pane_env" 2>&1)" && return 0
  err="$(tmux split-window -h -t "${session}:0" bash -lc "$pane_env" 2>&1)" && return 0
  err="$(tmux new-window -t "$session" -n k9s bash -lc "$pane_env" 2>&1)" && {
    tmux select-window -t "${session}:0"
    return 0
  }
  [[ -n "$err" ]] && printf '%s\n' "$err" >&2
  return 1
}

start_ops_dashboard_session() {
  local session="$1" left_cmd="$2" k9s_cmd="$3" work_runner="$4"
  local pane_init tmux_err
  tmux has-session -t "$session" 2>/dev/null && tmux kill-session -t "$session" 2>/dev/null || true
  pane_init="export GT_AI_OS_OPERATOR_OPS_DIR='${GT_AI_OS_OPERATOR_OPS_DIR}' GT_AI_OS_OPERATOR_STAGE_FILE='${GT_AI_OS_OPERATOR_STAGE_FILE}' GT_AI_OS_OPERATOR_STAGE_LOG='${GT_AI_OS_OPERATOR_STAGE_LOG}' GT_AI_OS_OPERATOR_WORK_LOG='${GT_AI_OS_OPERATOR_WORK_LOG}' GT_AI_OS_OPERATOR_LEFT_VIEW_MODE='${GT_AI_OS_OPERATOR_LEFT_VIEW_MODE}'; exec ${left_cmd}"
  # Detached sessions use tmux defaults (80x24); the client resizes on attach. Do not pass -x/-y from
  # COLUMNS/LINES — under sudo or some SSH sessions those values are non-numeric and tmux prints "height invalid".
  tmux_err="$(tmux new-session -d -s "$session" bash -lc "$pane_init" 2>&1)" || {
    [[ -n "$tmux_err" ]] && printf '%s\n' "$tmux_err" >&2
    return 1
  }
  tmux set-option -t "$session" history-limit 50000 2>/dev/null || true
  tmux set-option -t "$session" remain-on-exit on 2>/dev/null || true
  ops_dashboard_split_right_pane "$session" "$k9s_cmd" || return 1
  ops_dashboard_install_tmux_keys "$session" "${GT_AI_OS_OPERATOR_OPS_DIR}"
  nohup bash -lc "exec ${work_runner}" >/dev/null 2>&1 &
  echo $! > "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid"
  tmux select-pane -t "${session}:0.0" 2>/dev/null || true
  tmux display-message -t "$session" "GT AI OS ops dashboard — s/d=state log  n/k/a=pods  h=help (either pane)" 2>/dev/null || true
  return 0
}

build_ops_dashboard_work_cmd() {
  local script_path="$1"
  local ns="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"
  case "${COMMAND_MODE:-}" in
    non-interactive)
      printf '%s --ops-dashboard-reexec --non-interactive --privileged-reexec --version %q --repo %q --lan-ip %q --namespace %q --github-username %q' \
        "$script_path" "${VERSION}" "${RELEASE_REPO}" "${LAN_IP}" "${ns}" "${GITHUB_USERNAME}"
      ;;
    upgrade-non-interactive)
      printf '%s --ops-dashboard-reexec --upgrade-non-interactive --privileged-reexec --version %q --repo %q --namespace %q' \
        "$script_path" "${VERSION}" "${RELEASE_REPO}" "${ns}"
      ;;
    *)
      return 1
      ;;
  esac
}

maybe_wrap_ops_dashboard() {
  local work_override="${1:-}"
  [[ "${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}" == "1" ]] || return 0
  [[ "${GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD:-}" == "1" || "$OPS_DASHBOARD_REEXEC" -eq 1 ]] && return 0
  case "${COMMAND_MODE:-}" in
    interactive|upgrade-interactive)
      info "Interactive wizard runs in the foreground (ops dashboard disabled for prompts)"
      return 0
      ;;
  esac
  [[ -t 1 ]] || {
    warn "Not a TTY — ops dashboard disabled; continuing in plain mode"
    return 0
  }
  if ! command -v tmux >/dev/null 2>&1; then
    if ! ensure_tmux_for_ops_dashboard; then
      warn "tmux unavailable — ops dashboard disabled; continuing in plain mode"
      return 0
    fi
  fi

  local script_path session left_cmd k9s_cmd work_body work_runner ns
  script_path="$(resolve_script_path)"
  session="${GT_AI_OS_OPS_DASHBOARD_SESSION:-${DEFAULT_OPS_DASHBOARD_SESSION}}"
  ns="${NAMESPACE:-${GT_AI_OS_NAMESPACE:-}}"

  mkdir -p "${GT_AI_OS_OPERATOR_OPS_DIR}" 2>/dev/null || true
  ops_dashboard_paths
  ops_dashboard_begin_new_work_session
  operator_publish_stage "Starting ${COMMAND_MODE}..."

  left_cmd="${script_path} --internal-state-log-pane"
  k9s_cmd="${script_path} --internal-k9s-pane"
  if [[ -n "$ns" ]]; then
    k9s_cmd+=" --namespace ${ns}"
  fi

  if [[ -n "$work_override" ]]; then
    work_body="$work_override"
  elif work_cmd="$(build_ops_dashboard_work_cmd "$script_path")"; then
    work_body="${work_cmd}"
  else
    return 0
  fi

  work_runner="${GT_AI_OS_OPERATOR_OPS_DIR}/work-run-$$.sh"
  write_ops_work_runner_script "$work_runner" "$work_body" 1

  local tmux_rc=0 post_rc=0
  set +e
  info "operator build: ${OPERATOR_SCRIPT_ID} (ops dashboard)"
  start_ops_dashboard_session "$session" "$left_cmd" "$k9s_cmd" "$work_runner"
  tmux_rc=$?
  if [[ "$tmux_rc" -eq 0 ]]; then
    if [[ -n "${TMUX:-}" ]]; then
      ok "Ops dashboard session ${session} started (nested tmux — attach from outer session)"
      info "Run: tmux attach -t ${session}"
      exit 0
    fi
    ops_dashboard_attach_until_work_done "$session"
    if ops_dashboard_work_still_running; then
      info "Install/update still running in background."
      info "Attach: tmux attach -t ${session}"
      info "Log: tail -f ${GT_AI_OS_OPERATOR_WORK_LOG}"
      exit 0
    fi
    if [[ -t 1 ]]; then
      clear 2>/dev/null || true
    fi
    banner
    ops_dashboard_present_post_install_results
    post_rc=$?
    exit "$post_rc"
  fi
  set -e
  if [[ "$tmux_rc" -ne 0 ]]; then
    local work_pid=""
    if [[ -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" ]]; then
      work_pid="$(cat "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid" 2>/dev/null || true)"
    fi
    if tmux has-session -t "$session" 2>/dev/null && [[ -n "$work_pid" ]] && kill -0 "$work_pid" 2>/dev/null; then
      warn "Ops dashboard attach failed (tmux exit ${tmux_rc}, build ${OPERATOR_SCRIPT_ID}) — install continues in background"
      info "Attach: tmux attach -t ${session}"
      info "Log: tail -f ${GT_AI_OS_OPERATOR_WORK_LOG}"
      exit 0
    fi
    if [[ -n "$work_pid" ]]; then
      kill "$work_pid" 2>/dev/null || true
      rm -f "${GT_AI_OS_OPERATOR_OPS_DIR}/work.pid"
    fi
    tmux kill-session -t "$session" 2>/dev/null || true
    warn "Ops dashboard could not start (tmux exit ${tmux_rc}, build ${OPERATOR_SCRIPT_ID}) — continuing in plain mode"
    return 0
  fi
}

# Nuke teardown must never abort on empty grep, read EOF, or benign umount failures (set -euo pipefail).
unmount_stale_mounts() {
  local pattern="$1" label="$2"
  local umount_timeout="${GT_AI_OS_OPERATOR_UMOUNT_TIMEOUT:-20}"
  (
    set +e
    set +o pipefail
    local mount_list m count=0 failed=0 rc
    mount_list="$(mount 2>/dev/null | grep -F "${pattern}" | awk '{print $3}' | sort -ru)"
    if [[ -z "${mount_list}" ]]; then
      info "no ${label} mounts to unmount"
      exit 0
    fi
    while IFS= read -r m; do
      [[ -n "$m" ]] || continue
      info "umount -f -l ${m} (timeout ${umount_timeout}s)"
      umount_with_timeout "$m" "$umount_timeout"
      rc=$?
      if [[ "$rc" -eq 0 ]]; then
        count=$((count + 1))
      else
        failed=$((failed + 1))
        warn "umount timed out or failed for ${m} (exit ${rc}) — continuing nuke"
      fi
    done <<< "${mount_list}"
    if [[ "$count" -gt 0 ]]; then
      ok "unmounted ${count} ${label} mount(s)"
    fi
    if [[ "$failed" -gt 0 ]]; then
      warn "${failed} ${label} mount(s) still present — Nuke 3 will remove state paths"
    fi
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
  --k9s                      Open k9s against the GT AI OS RKE2 cluster (OOB kubeconfig)

Shared options:
  --help                     Show this help
  --no-ops-dashboard         Disable tmux ops dashboard during install/update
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
  GT_AI_OS_OPERATOR_OPS_DASHBOARD (default 1; set 0 to disable tmux dashboard)
  GT_AI_OS_OPERATOR_STAGE_FILE (current stage; under ${GT_AI_OS_OPERATOR_OPS_DIR})
  GT_AI_OS_OPERATOR_STAGE_LOG (append-only stage summary log)
  GT_AI_OS_OPERATOR_WORK_LOG (full install/update command output)

Ops dashboard (install/update on a TTY):
  Two-pane tmux layout: state log (left), cluster pods (right). Install/update runs in the background.
  Keys work from either pane (no Ctrl-b prefix): s=summary, d=detailed, n/k/a=pod scope, h=help popup.
  When install/update finishes, the dashboard closes and bootstrap credentials plus login URLs print here.
  Scroll log history while the dashboard is open: Ctrl-b then [. Detach early: Ctrl-b d — reattach: tmux attach -t ${DEFAULT_OPS_DASHBOARD_SESSION}
  Full interactive k9s: menu option 5 or --k9s

Examples:
  $0
  $0 --interactive
  $0 --non-interactive --version v3.0.0-dev-1.8 --lan-ip 10.1.0.211
  $0 --validate --namespace gt-ai-os-prod --lan-ip 10.1.0.211
  $0 --update-interactive --namespace gt-ai-os-prod --version v3.0.0-dev-1.8
  $0 --update-non-interactive --version v3.0.0-dev-1.8 --namespace gt-ai-os-prod
  $0 --nuke --yes --nuke-clear-auth
  $0 --k9s --namespace gt-ai-os-prod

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
  echo "    5) Cluster view (k9s)"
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
      5)
        COMMAND_MODE="k9s"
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
        warn "Enter 1, 2, 3, 4, 5, h, or q"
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

  # Refresh system binary only — never modify ${GT_AI_OS_OPERATOR_OPS_DIR} state or prefs.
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
  ops_dashboard_paths
  maybe_wrap_ops_dashboard "cd '${INSTALL_DIR}' && export GITHUB_TOKEN='${GT_AI_OS_GITHUB_TOKEN}' GT_AI_OS_GITHUB_TOKEN='${GT_AI_OS_GITHUB_TOKEN}' GITHUB_USERNAME='${GITHUB_USERNAME}' GT_AI_OS_INSTALL_FROM_BOOTSTRAP=1 GT_AI_OS_OPERATOR_STAGE_FILE='${GT_AI_OS_OPERATOR_STAGE_FILE}' GT_AI_OS_OPERATOR_STAGE_LOG='${GT_AI_OS_OPERATOR_STAGE_LOG}' GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD=1 && sudo -E bash ./install-ai-os.sh"
  step "Launch interactive installer"
  info "Running: sudo -E bash ./install-ai-os.sh"
  info "Install directory: ${INSTALL_DIR}"
  cd "$INSTALL_DIR"
  export GITHUB_TOKEN="$GT_AI_OS_GITHUB_TOKEN"
  export GT_AI_OS_GITHUB_TOKEN GITHUB_USERNAME
  export GT_AI_OS_INSTALL_FROM_BOOTSTRAP=1
  ops_dashboard_paths
  sudo -E bash ./install-ai-os.sh
}

run_non_interactive_install() {
  local ops_extract ops_root admin_asset ops_asset
  setup_admin_env
  maybe_arm_hint

  step "Install OS packages and Helm (if needed)"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl git python3 tar apparmor apparmor-utils open-iscsi cryptsetup zstd tmux
  command -v helm >/dev/null || curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

  maybe_wrap_ops_dashboard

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

  ops_dashboard_paths
  maybe_wrap_ops_dashboard "export GT_AI_OS_OPERATOR_STAGE_FILE='${GT_AI_OS_OPERATOR_STAGE_FILE}' GT_AI_OS_OPERATOR_STAGE_LOG='${GT_AI_OS_OPERATOR_STAGE_LOG}' GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD=1 NAMESPACE='${NAMESPACE:-}' GT_AI_OS_NAMESPACE='${NAMESPACE:-}' TO_VERSION='${TO_VERSION:-${VERSION:-}}' GT_AI_OS_UPGRADE_TO_VERSION='${GT_AI_OS_UPGRADE_TO_VERSION:-${VERSION:-}}' && sudo -E bash '${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh' upgrade"

  step "Launch interactive upgrade"
  info "Running: sudo bash ${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh upgrade"
  ops_dashboard_paths
  sudo -E bash "${OPERATOR_SCRIPTS_DIR}/manage-ai-os.sh" upgrade
}

run_upgrade_non_interactive() {
  maybe_wrap_ops_dashboard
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
  local dash_args=()
  [[ "${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}" == "0" ]] && dash_args=(--no-ops-dashboard)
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
    GT_AI_OS_OPERATOR_OPS_DASHBOARD="${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}" \
    "$0" \
    --non-interactive \
    --privileged-reexec \
    "${dash_args[@]}" \
    --version "$VERSION" \
    --repo "$RELEASE_REPO" \
    --lan-ip "$LAN_IP" \
    --namespace "$NAMESPACE" \
    --github-username "$GITHUB_USERNAME"
}

reexec_upgrade_non_interactive_as_root() {
  local dash_args=()
  [[ "${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}" == "0" ]] && dash_args=(--no-ops-dashboard)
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
    GT_AI_OS_OPERATOR_OPS_DASHBOARD="${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}" \
    "$0" \
    --upgrade-non-interactive \
    --privileged-reexec \
    "${dash_args[@]}" \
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
  OPS_DASHBOARD_REEXEC=0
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
  GT_AI_OS_OPERATOR_OPS_DASHBOARD="${GT_AI_OS_OPERATOR_OPS_DASHBOARD:-1}"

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
      --k9s)
        [[ -z "$COMMAND_MODE" ]] || die "Use only one command mode"
        COMMAND_MODE="k9s"
        shift
        ;;
      --privileged-reexec)
        PRIVILEGED_REEXEC=1
        shift
        ;;
      --ops-dashboard-reexec)
        OPS_DASHBOARD_REEXEC=1
        GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD=1
        export GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD
        shift
        ;;
      --no-ops-dashboard)
        GT_AI_OS_OPERATOR_OPS_DASHBOARD=0
        shift
        ;;
      --internal-stage-pane|--internal-state-log-pane)
        run_ops_state_log_pane
        exit 0
        ;;
      --internal-k9s-pane)
        shift
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --namespace)
              [[ $# -ge 2 ]] || die "--namespace requires a value"
              NAMESPACE="$2"
              export NAMESPACE GT_AI_OS_NAMESPACE="$NAMESPACE"
              shift 2
              ;;
            *)
              shift
              ;;
          esac
        done
        run_ops_k9s_pane
        exit 0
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
    case "$arg" in
      --privileged-reexec|--ops-dashboard-reexec|--internal-stage-pane|--internal-state-log-pane|--internal-k9s-pane)
        skip_system_install=1
        ;;
    esac
  done
  if [[ "$skip_system_install" -eq 0 ]]; then
    ensure_operator_system_command
  fi

  parse_args "$@"

  if [[ "$OPS_DASHBOARD_REEXEC" -eq 1 ]]; then
    export GT_AI_OS_OPERATOR_IN_OPS_DASHBOARD=1
    export GT_AI_OS_OPERATOR_STAGE_FILE="${GT_AI_OS_OPERATOR_STAGE_FILE:-${GT_AI_OS_OPERATOR_OPS_DIR}/stage.txt}"
  fi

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
      if [[ "$PRIVILEGED_REEXEC" -eq 0 && "$OPS_DASHBOARD_REEXEC" -eq 0 ]]; then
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
      if [[ "$PRIVILEGED_REEXEC" -eq 0 && "$OPS_DASHBOARD_REEXEC" -eq 0 ]]; then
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
    k9s)
      [[ "$PRIVILEGED_REEXEC" -eq 0 ]] || die "--privileged-reexec is internal only"
      run_gt_ai_os_k9s
      ;;
    *)
      die "Unknown command mode: ${COMMAND_MODE}"
      ;;
  esac
}

main "$@"
