#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
git config core.hooksPath scripts/hooks
echo "Git hooks now come from scripts/hooks (pre-push runs scripts/ci.sh quick)."
