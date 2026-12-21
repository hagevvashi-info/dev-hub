#!/usr/bin/env bash
# 完成品イメージ（1層目）の2つの選び方を、このマシンで1回ずつ流して確かめる。
#   1回目 手元ビルド: MDC_IMAGE=mdc-features:local（このマシンで devcontainer build する）
#   2回目 事前ビルド: MDC_IMAGE=ghcr.io/<owner>/<repo>/mdc-features@sha256:…（CI が作ったものを pull する）
# どちらも、VS Code の「Reopen in Container」と同じく devcontainer up で起動し（initializeCommand の
# pre-build.sh が完成品を用意する）、次を確かめる。
#   - .devcontainer/.env の MDC_IMAGE が選んだ値になっている
#   - 起動したコンテナのイメージが、その完成品の上に重なっている（完成品のレイヤーが先頭にそろう）
#   - コンテナに base の契約（/etc/mdc/contract）と code-server Feature の設定がある
#   - supervisord が code-server を RUNNING にし、ホストから /healthz が返る
#   - コンテナのユーザーから、中継経由でホストの Docker が使える（docker-socket Feature）
#   - crypt-mount・gocryptfs・age が PATH にあり、crypt-mount-reaper が RUNNING（encrypted-dirs Feature）
#   - ~/repos が symlink の集まりで、共有するリポジトリの root がホストと同じパスで見え、
#     ~/repos の各 symlink が root の中を指している（host-repos Feature）
#
# いま使っている clone とコンテナには触らない。一時フォルダに clone を作り、別の compose プロジェクト名
# （mdc-verify--mdc）と別のポート（+300、code-server は 4335）で起動し、終わったら止めて消す。
# 完成品のイメージ（mdc-features:local と pull したもの）は消さずに残す。
#
# 使い方（このリポジトリの clone のルートで）:
#   ./.devcontainer/host-scripts/verify-mdc-image-choice.sh [事前ビルドの MDC_IMAGE]
# 引数を省くと、GHCR の <owner>/<repo>/mdc-features:latest の digest を調べて使う。
#
# 要るもの: docker（buildx を含む）、git、curl、Dev Container CLI（devcontainer）か npx
# macOS の bash 3.2 でも動くように書いている（連想配列・${var,,}・mapfile を使わない）。
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "${SCRIPT_DIR}/../.." &>/dev/null && pwd)

LOCAL_IMAGE="mdc-features:local"
PROJECT="mdc-verify--mdc"
PORT_OFFSET=300
PORT_CODE_SERVER=$((4035 + PORT_OFFSET))
# CLI が PATH に無いときに npx で使う版（prepare-mdc-image.sh と同じ版）
DEVCONTAINER_CLI_VERSION="0.93.0"
# Dev Container CLI 0.93.0 は compose で /tmp に置いた Dockerfile を使い、bake 経由の
# docker compose build がその読み取りに --allow=fs.read を求めて止まる。bake を使わせない。
export COMPOSE_BAKE=false

if command -v devcontainer >/dev/null 2>&1; then
  devcontainer_cli=(devcontainer)
elif command -v npx >/dev/null 2>&1; then
  devcontainer_cli=(npx --yes "@devcontainers/cli@${DEVCONTAINER_CLI_VERSION}")
else
  echo "ERROR: Dev Container CLI (devcontainer) か npx が要ります" >&2
  exit 1
fi

# ── 事前ビルドの値を決める ─────────────────────────────
prebuilt="${1:-}"
if [ -z "${prebuilt}" ]; then
  origin_url="$(git -C "${REPOSITORY_ROOT}" remote get-url origin)"
  slug="$(printf '%s\n' "${origin_url}" | sed -E -e 's#^.*github\.com[:/]##' -e 's#\.git$##')"
  # リポジトリの名前を変えても古い URL が残っていることがあるので、GitHub に今の名前を聞く
  auth_header=()
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    auth_header=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  current="$(curl -fsSL ${auth_header[@]+"${auth_header[@]}"} "https://api.github.com/repos/${slug}" 2>/dev/null \
    | sed -n 's/^  "full_name": "\(.*\)",$/\1/p' | head -n 1 || true)"
  if [ -n "${current}" ]; then
    slug="${current}"
  fi
  image_repo="ghcr.io/$(printf '%s' "${slug}" | tr '[:upper:]' '[:lower:]')/mdc-features"
  digest="$(docker buildx imagetools inspect --format '{{json .Manifest.Digest}}' "${image_repo}:latest" | tr -d '"')"
  prebuilt="${image_repo}@${digest}"
fi
if ! [[ "${prebuilt}" =~ @sha256:[0-9a-f]{64}$ ]]; then
  echo "ERROR: 事前ビルドの値は digest 付きの名前にしてください: ${prebuilt}" >&2
  exit 1
fi

# ── 一時の clone を用意する ────────────────────────────
work="$(mktemp -d "${TMPDIR:-/tmp}/mdc-verify.XXXXXX")"
clone="${work}/dev-hub"
log="${work}/log.txt"

compose_down() {
  if [ -f "${clone}/.devcontainer/.env" ]; then
    # 共有するリポジトリの重ねも読む。読まないと、依存ディレクトリを覆う named volume が残る
    overlay=()
    if [ -f "${clone}/.devcontainer/docker-compose.repos.yml" ]; then
      overlay=(-f "${clone}/.devcontainer/docker-compose.repos.yml")
    fi
    docker compose --project-directory "${clone}/.devcontainer" \
      -f "${clone}/.devcontainer/docker-compose.yml" ${overlay[@]+"${overlay[@]}"} -p "${PROJECT}" \
      down -v --rmi local >>"${log}" 2>&1 || true
  fi
}

finish() {
  status=$?
  compose_down
  if [ "${status}" -ne 0 ]; then
    echo
    echo "---- 失敗。ログの末尾（全体は ${log}）----"
    tail -n 60 "${log}" 2>/dev/null || true
    echo "（一時フォルダ ${work} はログのために残しています）"
  else
    rm -rf "${work}"
  fi
}
trap finish EXIT

echo "== 準備"
echo "  元の clone: ${REPOSITORY_ROOT}（$(git -C "${REPOSITORY_ROOT}" rev-parse --short HEAD)）"
git clone --quiet "${REPOSITORY_ROOT}" "${clone}"
printf '%s\n' "${PROJECT}" > "${clone}/.devcontainer/mdc-compose-project-name"
printf '%s\n' "${PORT_OFFSET}" > "${clone}/.devcontainer/mdc-port-offset"
"${clone}/.devcontainer/host-scripts/setup.sh" >>"${log}" 2>&1
echo "  一時の clone: ${clone}（compose プロジェクト ${PROJECT}、code-server はホストの ${PORT_CODE_SERVER}）"

# 1行に1つずつ、イメージのレイヤー（diff ID）を出す
layers_of() {
  docker image inspect --format '{{range .RootFS.Layers}}{{println .}}{{end}}' "$1" | grep -v '^$'
}

results=""

run_round() {
  label="$1"
  value="$2"
  echo "== ${label}: MDC_IMAGE=${value}"
  if [ "${value}" = "${LOCAL_IMAGE}" ]; then
    rm -f "${clone}/.devcontainer/mdc-image"
  else
    printf '%s\n' "${value}" > "${clone}/.devcontainer/mdc-image"
  fi

  echo "  devcontainer up（完成品の用意と2層目のビルドを含む。数分かかります）"
  "${devcontainer_cli[@]}" up --workspace-folder "${clone}" --remove-existing-container >>"${log}" 2>&1

  grep -qx "MDC_IMAGE=\"${value}\"" "${clone}/.devcontainer/.env" \
    || { echo "ERROR: .devcontainer/.env の MDC_IMAGE が ${value} ではありません" >&2; return 1; }
  echo "  OK .devcontainer/.env の MDC_IMAGE が選んだ値"

  cid="$(docker ps -q --filter "label=com.docker.compose.project=${PROJECT}" --filter label=com.docker.compose.service=dev)"
  [ -n "${cid}" ] || { echo "ERROR: ${PROJECT} の dev コンテナが動いていません" >&2; return 1; }

  base_layers="$(layers_of "${value}")"
  dev_layers="$(layers_of "$(docker inspect --format '{{.Image}}' "${cid}")")"
  count="$(printf '%s\n' "${base_layers}" | wc -l | tr -d ' ')"
  [ "$(printf '%s\n' "${dev_layers}" | head -n "${count}")" = "${base_layers}" ] \
    || { echo "ERROR: コンテナのイメージが ${value} の上に重なっていません" >&2; return 1; }
  echo "  OK コンテナのイメージが完成品の上に重なっている（完成品のレイヤー ${count} 枚が先頭にそろう）"

  docker exec "${cid}" test -s /etc/mdc/contract \
    || { echo "ERROR: /etc/mdc/contract がありません" >&2; return 1; }
  features_d="$(docker exec "${cid}" sh -c 'ls /etc/supervisor/features.d/')"
  grep -q code-server <<< "${features_d}" \
    || { echo "ERROR: code-server Feature の supervisord 設定がありません" >&2; return 1; }
  echo "  OK base の契約と code-server Feature の設定がある"

  status_text=""
  i=0
  while [ "${i}" -lt 60 ]; do
    status_text="$(docker exec "${cid}" supervisorctl status 2>/dev/null || true)"
    if grep -Eq '^code-server +RUNNING' <<< "${status_text}"; then
      break
    fi
    i=$((i + 1))
    sleep 5
  done
  grep -Eq '^code-server +RUNNING' <<< "${status_text}" \
    || { printf '%s\n' "${status_text}" >>"${log}"; echo "ERROR: code-server が RUNNING になりません" >&2; return 1; }
  i=0
  until curl -fsS "http://127.0.0.1:${PORT_CODE_SERVER}/healthz" >/dev/null 2>&1; do
    i=$((i + 1))
    [ "${i}" -lt 30 ] || { echo "ERROR: ホストの ${PORT_CODE_SERVER} で /healthz が返りません" >&2; return 1; }
    sleep 2
  done
  echo "  OK code-server が RUNNING、ホストの ${PORT_CODE_SERVER} で /healthz が返る"

  docker exec -u "${USER}" "${cid}" docker version --format '{{.Server.Version}}' >>"${log}" 2>&1 \
    || { echo "ERROR: コンテナの ${USER} から docker が使えません（docker-socket Feature）" >&2; return 1; }
  echo "  OK コンテナの ${USER} から、中継経由でホストの Docker が使える"

  docker exec -u "${USER}" "${cid}" sh -c 'command -v crypt-mount && command -v gocryptfs && command -v age' >>"${log}" 2>&1 \
    || { echo "ERROR: crypt-mount・gocryptfs・age のどれかが PATH にありません（encrypted-dirs Feature）" >&2; return 1; }
  grep -Eq '^crypt-mount-reaper +RUNNING' <<< "${status_text}" \
    || { echo "ERROR: crypt-mount-reaper が RUNNING ではありません（encrypted-dirs Feature）" >&2; return 1; }
  echo "  OK crypt-mount などが PATH にあり、crypt-mount-reaper が RUNNING"

  # host-repos: コンテナの中で、generate-repos-mounts.sh が書いた mounts ファイルと照らし合わせる
  docker exec -u "${USER}" "${cid}" bash -c '
    set -euo pipefail
    json="${HOME}/'"$(basename "${clone}")"'/.devcontainer/tmp/repos-mounts.json"
    test -f "${json}" || { echo "mounts file missing: ${json}"; exit 1; }
    test -d ~/repos && test ! -L ~/repos || { echo "~/repos is not a plain directory"; exit 1; }
    while IFS=$'"'"'\t'"'"' read -r path home_link; do
      test -d "${path}" || { echo "shared root not visible: ${path}"; exit 1; }
      if [ "${home_link}" != null ]; then
        [ "$(readlink -f "${home_link}")" = "$(readlink -f "${path}")" ] || { echo "alias ${home_link} does not lead to ${path}"; exit 1; }
      fi
    done < <(jq -r ".roots[] | [.path, (.home_link // \"null\")] | @tsv" "${json}")
    for link in ~/repos/*; do
      [ -L "${link}" ] || continue
      target="$(readlink "${link}")"
      jq -e --arg t "${target}" "any(.roots[].path; . as \$p | (\$t == \$p) or (\$t | startswith(\$p + \"/\")))" "${json}" >/dev/null \
        || { echo "${link} points outside the shared roots: ${target}"; exit 1; }
    done
    echo "roots: $(jq ".roots | length" "${json}"), links in ~/repos: $(find ~/repos -maxdepth 1 -type l | wc -l)"
  ' >>"${log}" 2>&1 || { echo "ERROR: 共有するリポジトリの形が mounts ファイルと合いません（host-repos Feature）" >&2; return 1; }
  echo "  OK ~/repos は symlink の集まりで、共有するリポジトリの root がホストと同じパスで見える"

  compose_down
  results="${results}  ${label}: 合格（${value}）
"
}

run_round "1回目 手元ビルド" "${LOCAL_IMAGE}"
run_round "2回目 事前ビルド" "${prebuilt}"

echo "== 結果"
printf '%s' "${results}"
