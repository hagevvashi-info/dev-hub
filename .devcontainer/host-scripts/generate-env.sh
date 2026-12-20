#!/usr/bin/env bash

set -euox pipefail

# カレントディレクトリを固定
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "$SCRIPT_DIR/../.." &>/dev/null && pwd)
cd "${REPOSITORY_ROOT}"

echo "🔧 Generating build environment variables..."

# リポジトリ名を取得（ディレクトリ名から）
MDC_REPO_ROOT=$(basename "$(cd "${REPOSITORY_ROOT}" && pwd)")

# compose のプロジェクト名は clone（フォルダ名）ごとに変える。
# 同じマシンに clone が2つあっても、コンテナ・volume・devcontainer up の対象が混ざらないようにするため。
# 例: フォルダ名 dev-hub なら dev-hub--mdc、改名前の hagevvashi.info-dev-hub なら hagevvashi-info-dev-hub--mdc。
# 環境変数 MDC_COMPOSE_PROJECT_NAME か .devcontainer/mdc-compose-project-name（git 管理外、1行）で上書きできる。
# volume（redis-data、mise-*）はプロジェクト名ごとにできるので、以前の volume を使い続けたいときは以前の名前を書く。
if [ -z "${MDC_COMPOSE_PROJECT_NAME:-}" ] && [ -f .devcontainer/mdc-compose-project-name ]; then
  MDC_COMPOSE_PROJECT_NAME="$(tr -d '[:space:]' < .devcontainer/mdc-compose-project-name)"
fi
if [ -z "${MDC_COMPOSE_PROJECT_NAME:-}" ]; then
  MDC_COMPOSE_PROJECT_NAME="$(printf '%s' "${MDC_REPO_ROOT}" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9_-]/-/g' -e 's/^[^a-z0-9]*//')--mdc"
fi

# ホストに公開するポートは「既定のポート + オフセット」。
# 同じマシンで2つの clone を同時に動かすときは、片方のオフセットを変える。
# オフセットは環境変数 MDC_PORT_OFFSET か .devcontainer/mdc-port-offset（git 管理外、数字1つ）。既定は 0。
MDC_PORT_OFFSET="${MDC_PORT_OFFSET:-}"
if [ -z "${MDC_PORT_OFFSET}" ] && [ -f .devcontainer/mdc-port-offset ]; then
  MDC_PORT_OFFSET="$(tr -d '[:space:]' < .devcontainer/mdc-port-offset)"
fi
MDC_PORT_OFFSET="${MDC_PORT_OFFSET:-0}"
case "${MDC_PORT_OFFSET}" in
  ''|*[!0-9]*) echo "ERROR: MDC_PORT_OFFSET must be a non-negative number (got: ${MDC_PORT_OFFSET})" >&2; exit 1 ;;
esac

# .envファイルのみ生成
cat > .devcontainer/.env << EOF
UID="$(id -u)"
GID="$(id -g)"
UNAME="$(whoami)"
GNAME="$(id -n -g | sed 's/ /\\u00A0/g')"
MDC_REPO_ROOT="${MDC_REPO_ROOT}"
MDC_COMPOSE_PROJECT_NAME="${MDC_COMPOSE_PROJECT_NAME}"
MDC_PORT_CODE_SERVER="$((4035 + MDC_PORT_OFFSET))"
MDC_PORT_SUPERVISORD="$((4222 + MDC_PORT_OFFSET))"
MDC_PORT_PROCESS_COMPOSE="$((4040 + MDC_PORT_OFFSET))"
MDC_PORT_DIFIT="$((4025 + MDC_PORT_OFFSET))"
MDC_PORT_NGINX_DASHBOARD="$((4802 + MDC_PORT_OFFSET))"
MDC_PORT_REDISINSIGHT="$((4803 + MDC_PORT_OFFSET))"
MDC_PORT_STATIC_FILE_SERVER="$((4001 + MDC_PORT_OFFSET))"
MDC_PORT_CCHV="$((4012 + MDC_PORT_OFFSET))"
MDC_PORT_SLACK_MCP_OAUTH="$((3118 + MDC_PORT_OFFSET))"
EOF

# ホスト Docker daemon の API バージョンを検出
# Docker CLI の自動 API version negotiation 機能を利用
echo "🔍 Detecting host Docker daemon API version..."
DETECTED_API_VERSION=$(docker version --format '{{.Server.APIVersion}}' 2>/dev/null || echo "")

# 検出失敗時のフォールバック処理
if [ -z "$DETECTED_API_VERSION" ]; then
  echo "⚠️  Warning: Failed to detect Docker daemon API version. Using fallback version 1.43"
  DETECTED_API_VERSION="1.43"
else
  echo "✅ Detected Docker daemon API version: $DETECTED_API_VERSION"
fi

# .env ファイルに DOCKER_API_VERSION を追加
cat >> .devcontainer/.env << EOF
DOCKER_API_VERSION="${DETECTED_API_VERSION}"
EOF

echo "✅ Environment variables generated:"
cat .devcontainer/.env
