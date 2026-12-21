#!/usr/bin/env bash

set -euox pipefail

# カレントディレクトリを固定
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIR/../.." &>/dev/null && pwd)
cd "${REPOSITORY_ROOT}"

./.devcontainer/host-scripts/monitor-attached.sh
./.devcontainer/host-scripts/host-debug-dispatcher.sh
./.devcontainer/host-scripts/generate-env.sh
# 共有するリポジトリのマウント（docker-compose.repos.yml と tmp/repos-mounts.json）。
# 無いときだけ作り、変わっていても書き換えない（--startup の説明はスクリプトの冒頭）。
./.devcontainer/host-scripts/generate-repos-mounts.sh --startup
./.devcontainer/host-scripts/load-autofs-module.sh
./.devcontainer/host-scripts/prepare-mdc-image.sh
