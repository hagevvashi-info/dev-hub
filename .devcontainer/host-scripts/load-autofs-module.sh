#!/usr/bin/env bash
#
# Docker が動いているカーネルに autofs を読み込む（ホスト側、initializeCommand から実行）。
#
# 暗号化ディレクトリのアクセス駆動マウント（*.plain を開くと gocryptfs がマウントされる）は、
# コンテナの中の automount が、Docker を動かしているカーネルの autofs を使って実現している。
# Linux の多くのディストリビューションは起動時から autofs を載せているが、macOS の
# Docker 環境（Docker Desktop・Rancher Desktop・colima などの Linux VM）は autofs を
# モジュールとして持つだけで読み込んでいないことがある。
#
# コンテナの中からはモジュールを読み込めない（CAP_SYS_MODULE が無く、VM の
# /lib/modules も見えない）。そこで特権コンテナから VM の PID 1 の mount namespace へ入り、
# VM 自身の modprobe を実行する。docker 経由にするのは、ホストが macOS でも Linux でも、
# Docker の VM が何であっても同じ手順で届くためである。
#
# 読み込めなくても DevContainer の起動は止めない。autofs が無いとき、コンテナ側は
# 警告を出してアクセス駆動マウントを諦め、bin/crypt-mount による手動マウントだけが使える。

set -uo pipefail

IMAGE="${AUTOFS_HELPER_IMAGE:-alpine}"

# 判定もモジュールを読み込む先と同じカーネル（Docker のカーネル）を見る必要があるので、
# ホストの /proc/filesystems ではなくコンテナの中から見る
kernel_has_autofs() {
  docker run --rm "${IMAGE}" grep -qw autofs /proc/filesystems 2>/dev/null
}

if kernel_has_autofs; then
  echo "✅ autofs: already available in the Docker kernel"
  exit 0
fi

echo "🔧 autofs: loading autofs4 into the Docker kernel"
if docker run --rm --privileged --pid=host "${IMAGE}" nsenter -t 1 -m -- modprobe autofs4 2>&1 \
   && kernel_has_autofs; then
  echo "✅ autofs: loaded"
else
  echo "⚠️  autofs: could not load. Access-driven crypt mounts are off; use bin/crypt-mount by hand." >&2
fi
exit 0
