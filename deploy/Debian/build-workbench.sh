#!/bin/bash
# Builds the Workbench in /opt/mariadb-shell-workbench, from the tree that is there. Run as root by the
# setup-workbench.sh of each setup and by Proxmox/prepare-template.sh.
set -euo pipefail
cd /opt/mariadb-shell-workbench
npm ci --no-audit --no-fund
npm run download:plugins
NODE_OPTIONS=--max-old-space-size=4096 npm run build
