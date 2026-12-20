#!/usr/bin/env bash
# 完成品イメージ（1層目 = 公開ベース + Feature）を用意し、2層目が FROM する名前を
# .devcontainer/.env の MDC_IMAGE に書く。pre-build.sh から、generate-env.sh の後に呼ばれる。
#
# どちらの完成品を使うかは MDC_IMAGE の値で決まる（強い順）:
#   1. 環境変数 MDC_IMAGE
#   2. .devcontainer/mdc-image（このマシンだけの設定。git 管理外。1行で値を書く）
#   3. 既定値 mdc-features:local
#
#   mdc-features:local   このマシンで .devcontainer/image/devcontainer.json から
#                        devcontainer build する（手元ビルド）
#   それ以外             CI が作って GHCR に置いた完成品（事前ビルド）。digest 付きの名前を書く。
#                        docker pull するだけで、このマシンではビルドしない
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "${SCRIPT_DIR}/../.." &>/dev/null && pwd)
cd "${REPOSITORY_ROOT}"

LOCAL_IMAGE="mdc-features:local"
CHOICE_FILE=".devcontainer/mdc-image"
ENV_FILE=".devcontainer/.env"
IMAGE_CONFIG=".devcontainer/image/devcontainer.json"
# CLI が PATH に無いときに npx で使う版（features リポジトリのテストと同じ版）
DEVCONTAINER_CLI_VERSION="0.93.0"

mdc_image="${MDC_IMAGE:-}"
source_of_value="environment variable MDC_IMAGE"
if [ -z "${mdc_image}" ] && [ -f "${CHOICE_FILE}" ]; then
  mdc_image="$(sed -e 's/#.*//' -e 's/[[:space:]]//g' "${CHOICE_FILE}" | grep -v '^$' | head -n 1 || true)"
  source_of_value="${CHOICE_FILE}"
fi
if [ -z "${mdc_image}" ]; then
  mdc_image="${LOCAL_IMAGE}"
  source_of_value="default"
fi
echo "MDC_IMAGE=${mdc_image} (from ${source_of_value})"

if [ "${mdc_image}" = "${LOCAL_IMAGE}" ]; then
  if command -v devcontainer >/dev/null 2>&1; then
    devcontainer_cli=(devcontainer)
  elif command -v npx >/dev/null 2>&1; then
    devcontainer_cli=(npx --yes "@devcontainers/cli@${DEVCONTAINER_CLI_VERSION}")
  else
    echo "ERROR: building ${LOCAL_IMAGE} needs the Dev Container CLI (devcontainer) or npx on this machine." >&2
    echo "       Install one of them, or set MDC_IMAGE to an image that CI built." >&2
    exit 1
  fi
  echo "Building ${LOCAL_IMAGE} from ${IMAGE_CONFIG} ..."
  "${devcontainer_cli[@]}" build \
    --workspace-folder "${REPOSITORY_ROOT}" \
    --config "${IMAGE_CONFIG}" \
    --image-name "${LOCAL_IMAGE}"
else
  if ! [[ "${mdc_image}" =~ @sha256:[0-9a-f]{64}$ ]]; then
    echo "ERROR: MDC_IMAGE must be ${LOCAL_IMAGE} or an image pinned by digest (<name>@sha256:<64 hex>): ${mdc_image}" >&2
    exit 1
  fi
  echo "Pulling ${mdc_image} ..."
  docker pull "${mdc_image}"
fi

# generate-env.sh が作った .env に足す（前回の値があれば置き換える）
touch "${ENV_FILE}"
tmp="$(mktemp)"
grep -v '^MDC_IMAGE=' "${ENV_FILE}" > "${tmp}" || true
echo "MDC_IMAGE=\"${mdc_image}\"" >> "${tmp}"
cat "${tmp}" > "${ENV_FILE}"
rm -f "${tmp}"
echo "Wrote MDC_IMAGE to ${ENV_FILE}"
