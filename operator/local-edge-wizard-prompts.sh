#!/usr/bin/env bash
# Shared install-wizard copy for local-dev browser host prompts.
# Source from install-ai-os.sh, manage-ai-os.sh, and gt-ai-os-operator.sh.

normalize_local_edge_host_input() {
  local value="$1"
  value="${value#https://}"
  value="${value#http://}"
  value="${value%%/*}"
  value="${value%%:*}"
  printf '%s' "$value"
}

print_control_panel_local_edge_guidance() {
  echo
  echo -e "  ${BOLD}Control Panel: IP, DNS Hostname, or FQDN${RESET}"
  echo -e "  ${DIM}Input one of the following – (This can be different than the Tenant App's network config you will set in the step after this one):${RESET}"
  echo -e "  ${DIM}  - Your static IP from Step 2.1,${RESET}"
  echo -e "  ${DIM}  - An internal DNS hostname routing to your static IP, or${RESET}"
  echo -e "  ${DIM}  - A FQDN that routes to your static IP via NAT port forwarding or tunneling.${RESET}"
}

print_tenant_local_edge_guidance() {
  echo
  echo -e "  ${BOLD}Tenant App: IP, DNS Hostname, or FQDN${RESET}"
  echo -e "  ${DIM}Input one of the following – (This can be different than the Control Panel App's network config you set in the step prior to this one):${RESET}"
  echo -e "  ${DIM}  - Your static IP from Step 2.1,${RESET}"
  echo -e "  ${DIM}  - an internal DNS hostname routing to your static IP, or${RESET}"
  echo -e "  ${DIM}  - a FQDN that routes to your static IP via NAT port forwarding or tunneling.${RESET}"
}

print_expose_host_over_https_to_lan_prompt() {
  echo -e "\n  ${YELLOW}?${RESET}  ${BOLD}Expose host over HTTPS to LAN?${RESET} ${DIM}(y/N)${RESET}"
}
