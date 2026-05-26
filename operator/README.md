# GT AI OS operator CLI

Single system command for **local-dev** installs and day-two operations on Ubuntu x86_64 and DGX Spark ARM.

## Bootstrap (once per host)

```bash
curl -fsSL https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/main/operator/gt-ai-os-operator.sh -o gt-ai-os-operator.sh
chmod +x gt-ai-os-operator.sh
./gt-ai-os-operator.sh
```

First run installs **`/usr/local/bin/gt-ai-os-operator`** and shows the operator menu.

## Day-to-day

```bash
gt-ai-os-operator              # menu: Install, Update, Validate, Nuke
gt-ai-os-operator --help
```

## Direct flags

| Action | Flag |
| --- | --- |
| Install (interactive) | `--interactive` |
| Install (non-interactive) | `--non-interactive` |
| Validate & sign in | `--validate` |
| Update (interactive) | `--update-interactive` |
| Update (non-interactive) | `--update-non-interactive` |
| Nuke host | `--nuke [--yes] [--nuke-clear-auth]` |

## Full runbook

[GT3 Install — local network](https://github.com/GT-Edge-AI-Internal/gt-ai-os/blob/dev/gt-ai-os/docs/operations/GT3-INSTALL-LOCAL-DEV-RUNBOOK.md)

## Source of truth

Developed in **`gt-ai-os/scripts/gt-ai-os-operator.sh`**. Sync with **`scripts/sync-gt-ai-os-operator-to-instructions.sh`**.
