#!/usr/bin/env bash

# ${1}配下の1階層目の全て *.encrypted ディレクトリをマウント

set -euox pipefail

# Determine the project root directory based on the script's location.
# This allows the script to be run from any directory.
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
# Adjust the number of '../' based on the script's depth relative to the project root.
PROJECT_ROOT=$(cd "${SCRIPT_DIR}/.." &>/dev/null && pwd)
export PROJECT_ROOT # Export for any child scripts that might need it

MOUNT_ROOT_DIR=${1}

# 一括マウントの上限。gocryptfs は 1 マウントごとに十数スレッドを常駐させるため、
# 数百件を一度にマウントするとコンテナのプロセス数の上限を使い切る。
# 横断して読むだけなら bin/crypt-with で 1 件ずつ通す。
CRYPT_MAX_MOUNTS="${CRYPT_MAX_MOUNTS:-20}"

count_gocryptfs_mounts() {
  grep -c ' - fuse\.gocryptfs ' /proc/self/mountinfo || true
}

cd "${PROJECT_ROOT}"
pwd

# .encrypted ディレクトリを取得し、.encrypted を削除した名前で crypt-mount を実行
echo "🔓 Mounting all archive directories..."
echo ""

find "${MOUNT_ROOT_DIR}" -maxdepth 1 -type d -name "*.encrypted" | sort | while read -r encrypted_dir; do
  # ファイル名を取得（フルパスから名前のみ抽出）
  dir_name=$(basename "${encrypted_dir}")

  # .encryptedを削除
  mount_name="${dir_name%.encrypted}"

  if [ "$(count_gocryptfs_mounts)" -ge "${CRYPT_MAX_MOUNTS}" ]; then
    echo "⚠️  ${CRYPT_MAX_MOUNTS} mounts reached (CRYPT_MAX_MOUNTS). Stopping here."
    echo "   Use bin/crypt-with to go through many directories one at a time."
    exit 1
  fi

  echo "📁 Mounting: ${mount_name}"
  ./bin/crypt-mount "${MOUNT_ROOT_DIR}/${mount_name}"
done

echo ""
echo "✅ All archives mounted successfully!"
