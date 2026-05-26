# GT AI OS install bootstrap

Standalone installer for fresh **local-dev** single-node installs (Ubuntu x86_64 and DGX Spark ARM).

## Quick start

**Interactive (recommended):**

```bash
curl -fsSL https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/main/install-bootstrap/get-install-ai-os.sh -o get-install-ai-os.sh
chmod +x get-install-ai-os.sh
./get-install-ai-os.sh --interactive
```

**Non-interactive:**

```bash
curl -fsSL https://raw.githubusercontent.com/GT-Edge-AI-Internal/GT-AI-OS-Instructions/main/install-bootstrap/get-install-ai-os.sh -o get-install-ai-os.sh
chmod +x get-install-ai-os.sh
./get-install-ai-os.sh --non-interactive \
  --version "v3.0.0-dev-1.8" \
  --lan-ip "10.1.0.211" \
  --namespace "gt-ai-os-prod"
```

Omit flags to be prompted for any missing values.

## Modes

| Mode | Flag | What it does |
| --- | --- | --- |
| Interactive | `--interactive` (default) | Prompts for GitHub PAT, downloads operator scripts, runs `install-ai-os.sh` wizard |
| Non-interactive | `--non-interactive` | Full install via `gt-ai-os-admin install --yes` (no wizard) |

## GitHub access

You need a **fine-grained PAT** with **Read** on **Metadata** and **Contents** for **`GT-Edge-AI-Internal/gt-ai-os-release`** only.

## Full runbook

See the product repo runbook: [GT3 Install — local network](https://github.com/GT-Edge-AI-Internal/gt-ai-os/blob/dev/gt-ai-os/docs/operations/GT3-INSTALL-LOCAL-DEV-RUNBOOK.md).

## Source of truth

Developed in **`gt-ai-os/scripts/get-install-ai-os.sh`**. This folder is the operator-facing publish location alongside the instructions wiki. Each **`gt-ai-os-release`** publish also attaches the same script as a release asset.
