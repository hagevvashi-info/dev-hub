#!/usr/bin/env bash

set -euox pipefail

# カレントディレクトリを固定
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "${SCRIPT_DIR}/../.." &>/dev/null && pwd)
cd "${REPOSITORY_ROOT}"

# 暗号化ディレクトリのアクセス駆動マウント（autofs）を、autofs が後から使えるように
# なったコンテナでも動かす。コンテナがカーネルの autofs より先に起動していると
# （Docker の VM を再起動してコンテナだけが先に復帰した場合など）、起動時の
# autofs-setup は警告を出して飛ばし、automount は待機したままになる。
# initializeCommand の load-autofs-module.sh が読み込んだ後でも、そのままでは起動しない。
# s6 のコマンドは /command にあり、sudo の secure_path で PATH から落ちるので足す。
if grep -qw autofs /proc/filesystems && ! pgrep -x automount >/dev/null; then
  echo "🔧 autofs: automount is not running; regenerating the map and starting it"
  if sudo -n env PATH="/command:${PATH}" /etc/s6-overlay/scripts/autofs-setup.sh \
     && sudo -n env PATH="/command:${PATH}" s6-svc -r /run/service/autofs-daemon; then
    echo "✅ autofs: automount started"
  else
    echo "⚠️  autofs: could not start automount; use bin/crypt-mount by hand"
  fi
fi

printf 'trigger\n' > "${WATCH_FILE}"
