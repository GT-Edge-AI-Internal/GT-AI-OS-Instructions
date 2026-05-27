# GT AI OS operator CLI

Single system command for **local-dev** installs and day-two operations on Ubuntu x86_64 and DGX Spark ARM.

## Bootstrap (once per host — re-run to refresh)

Downloads the **latest** operator from GitHub and **replaces** any older **`./gt-ai-os-operator.sh`** and **`/usr/local/bin/gt-ai-os-operator`**.

```bash
curl -fsSL "https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/operator-latest/operator/gt-ai-os-operator.sh" -o gt-ai-os-operator.sh
chmod +x gt-ai-os-operator.sh
sudo install -m 0755 gt-ai-os-operator.sh /usr/local/bin/gt-ai-os-operator
gt-ai-os-operator
```

Re-run this block before **Install**, **Update**, or **Nuke** whenever GT publishes an operator fix.

## Day-to-day

```bash
gt-ai-os-operator              # menu: Install, Update, Validate, Nuke, Cluster view
gt-ai-os-operator --help
```

## Ops dashboard (install / update)

On a normal terminal with **tmux**, install and update open a two-pane dashboard:

| Pane | Content | Sticky header controls |
| --- | --- | --- |
| **Left** | State log (summary or detailed output) | **GT AI OS — state log** · **s/d/n/k/a/h** |
| **Right** | Cluster pods (auto-refresh) | **GT AI OS — cluster pods** · **n/k/a** scope |

**s/d/n/k/a/h** work from **either pane** (no Ctrl-b prefix). **h** opens the help popup. When install/update finishes, the dashboard closes and credentials plus login URLs print on your terminal.

Scroll log history while the dashboard is open: **Ctrl-b [**. Detach early: **Ctrl-b d** · Reattach: `tmux attach -t gt-ai-os-ops`.

Full interactive **k9s**: menu **5** or **`--k9s`**.

Disable dashboard: `GT_AI_OS_OPERATOR_OPS_DASHBOARD=0` or `--no-ops-dashboard`.

## Direct flags

| Action | Flag |
| --- | --- |
| Install (interactive) | `--interactive` |
| Install (non-interactive) | `--non-interactive` |
| Validate & sign in | `--validate` |
| Update (interactive) | `--update-interactive` |
| Update (non-interactive) | `--update-non-interactive` |
| Cluster view (k9s) | `--k9s [--namespace …]` |
| Nuke host | `--nuke [--yes] [--nuke-clear-auth]` |
| Skip ops dashboard | `--no-ops-dashboard` |

## Release compatibility

The operator CLI is **separate** from GT AI OS release tarballs. It downloads **`gt-ai-os-admin`** and **`gt-ai-os-operator-scripts`** for the release you choose (for example **`latest`** → currently **`v3.0.0-dev-1.7`**). The ops dashboard, k9s wrapper, and detailed install log work with any published release that includes those assets.

## Full runbook

[GT3 Install — local network](https://github.com/GT-Edge-AI-Internal/gt-ai-os/blob/dev/gt-ai-os/docs/operations/GT3-INSTALL-LOCAL-DEV-RUNBOOK.md)

## Source of truth

Developed in **`gt-ai-os/scripts/gt-ai-os-operator.sh`**. Sync with **`scripts/sync-gt-ai-os-operator-to-instructions.sh`**.
