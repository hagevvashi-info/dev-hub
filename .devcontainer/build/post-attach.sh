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
    echo "⚠️  autofs: could not start automount; use crypt-mount by hand"
  fi
fi

# 共有するリポジトリのマウントが、このコンテナに当たっているか。
# ホストで設定が変わったのにまだ反映していない（pre-build.sh の --startup が書いた印がある）、
# または依存ディレクトリの覆い（named volume）が当たらずホストの中身が見えているときに知らせる。
REPOS_STALE="${REPOSITORY_ROOT}/.devcontainer/tmp/repos-mounts.stale"
REPOS_MOUNTS_JSON="${REPOSITORY_ROOT}/.devcontainer/tmp/repos-mounts.json"
[ ! -f "${REPOS_STALE}" ] || cat "${REPOS_STALE}"
if [ -f "${REPOS_MOUNTS_JSON}" ]; then
  while IFS= read -r masked; do
    [ -n "${masked}" ] || continue
    if ! awk -v t="${masked}" '$5 == t { f = 1 } END { exit f ? 0 : 1 }' /proc/self/mountinfo; then
      echo "⚠️  repos: ${masked} is not masked in this container (the host's copy is visible); reopen the container to apply the mounts"
    fi
  done < <(jq -r '.masked[]?.path' "${REPOS_MOUNTS_JSON}")
fi

if [ -n "${WATCH_FILE:-}" ]; then
  printf 'trigger\n' > "${WATCH_FILE}"
fi

# 起動が最後まで通ったかを判定する（ベースの mdc-check-startup）。通っていなければ理由を出して
# 非 0 で終わり、この後の手順を止める。起動の失敗は docker logs にしか出ず、up は成功で返るため。
set +x
if ! command -v mdc-check-startup >/dev/null 2>&1; then
  echo "ERROR: このイメージには mdc-check-startup がありません。ベース v0.2.1 より前の完成品です。" >&2
  echo "       MDC_IMAGE を新しい完成品にしてください（手元ビルドなら作り直し、事前ビルドなら新しい digest）。" >&2
  exit 1
fi
mdc-check-startup
