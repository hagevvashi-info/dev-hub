# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# hagevvashi.info-dev-hub DevContainer イメージ（2層構成の2層目）
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# 1層目: 完成品イメージ = 公開ベース ghcr.io/monolithic-dev-container/base + Feature
#   - 定義: .devcontainer/image/devcontainer.json（devcontainer build だけが読む）
#   - どの完成品を使うかは MDC_IMAGE で選ぶ。値は host-scripts/prepare-mdc-image.sh が
#     .devcontainer/.env に書き、docker-compose.yml の build args で渡る
#       mdc-features:local                    このマシンで devcontainer build したもの（手元ビルド）
#       <GHCR の名前>@sha256:<digest>         CI が作って置いたもの（事前ビルド）
#   - ベースはホストに依存しないダミーユーザー mdc（UID/GID 10000）でビルドされている
#   - apt パッケージ、s6-overlay と各サービス定義、supervisord・process-compose の重ね読み、
#     シェル設定（/etc/skel）、mise と .mise.toml のツール群、docker-entrypoint.sh、
#     docker.sock の境界プロキシ（socat の docker-sock-proxy）はベースに、
#     code-server は Feature に入っている
# 2層目（このファイル）: ホストのユーザーへの付け替えと、dev-hub 固有の設定だけを置く。
#   MDC_IMAGE がどちらでも、ここから先は同じ。
# 対応 platform: linux/amd64, linux/arm64
ARG MDC_IMAGE=mdc-features:local
FROM ${MDC_IMAGE}

ARG GID
ARG GNAME
ARG UID
ARG UNAME
ARG MDC_REPO_ROOT
ARG MDC_COMPOSE_PROJECT_NAME

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# dev-hub 固有: Playwright 本体と Playwright 管理の Chromium
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# ベースは @playwright/mcp と chrome-for-testing を入れるが、playwright パッケージ本体は入れない。
# dev-hub では .claude/skills/visual-check が $(npm root -g)/playwright を require し、
# members/*/ の browse-lite 設定が ~/.cache/ms-playwright の Chromium を使うため、ここで足す。
#
# ユーザーを付け替える前に、ベースのダミーユーザー mdc のままで入れる。
# /mise は mdc 所有のまま残す。docker-compose.yml が /mise を named volume にし、
# 初回起動時に docker-entrypoint.sh（Phase 1.5.1）が実ユーザーへ所有権を揃える。
# 薄い層で /mise を chown -R すると /mise 全体が層に複製されるため、ここでは chown しない。
#
# npm は mise が入れた node のうち最も新しい版（.mise.toml の先頭 = 既定の版）を直接使う。
# mise exec を通すと .mise.toml の "latest" 指定が新しい版に解決され、この層に別の版が入りうるため。
# playwright の版は従来どおりビルド時点の最新（DL3016 は承知で外す）。
# hadolint ignore=DL3066
USER mdc
# hadolint ignore=DL3016
RUN NPM_PATH="$(find /mise/installs/node -mindepth 3 -maxdepth 3 -path '*/bin/npm' | sort -V | tail -n 1)" && \
    if [ -z "${NPM_PATH}" ]; then \
      echo "ERROR: /mise/installs/node に npm が見つかりません（ベースイメージの mise node を確認）" >&2; \
      exit 1; \
    fi && \
    NODE_BIN_DIR="$(dirname "${NPM_PATH}")" && \
    export PATH="${NODE_BIN_DIR}:${PATH}" && \
    npm install -g playwright && \
    playwright install --with-deps chromium && \
    mise reshim && \
    rm -rf "${HOME}/.npm"

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# ホストのユーザーへの付け替え（mdc -> ${UNAME}）
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# 1. ホスト由来のグループを確保する（GID 衝突はベースの setup-group.sh が空き GID へ退避して解く）
# 2. UNAME≠mdc ならユーザー名とホームを付け替え、/home/mdc を指す絶対パスの symlink と
#    uv tools の shebang 等を新しいホームへ書き換える
# 3. UID・主グループ・補助グループ（supervisor, docker）を揃え、ダミーのグループを消す
# 4. sudoers、MDC_REPO_ROOT ディレクトリ、env.sh への追記、所有権を揃える
#
# docker.sock の GID はここでは扱わない。ホストのソケットは /var/run/docker-host.sock に
# マウントし、ベースの docker-sock-proxy（socat）が /var/run/docker.sock を root:docker で中継する。
# hadolint ignore=DL3002,DL3066
USER root
RUN /usr/local/bin/setup-group.sh "${GNAME}" "${GID}" && \
    if [ "${UNAME}" != "mdc" ]; then \
      usermod -l "${UNAME}" -d "/home/${UNAME}" mdc && \
      mv /home/mdc "/home/${UNAME}" && \
      find "/home/${UNAME}" -type l | while IFS= read -r link; do \
        target="$(readlink "${link}")"; \
        case "${target}" in \
          /home/mdc/*) ln -sfn "/home/${UNAME}/${target#/home/mdc/}" "${link}" ;; \
        esac; \
      done && \
      if [ -d "/home/${UNAME}/.local/share/uv/tools" ]; then \
        grep -rlI "/home/mdc/" "/home/${UNAME}/.local/share/uv/tools" 2>/dev/null \
          | xargs -r sed -i "s|/home/mdc/|/home/${UNAME}/|g"; \
      fi; \
    fi && \
    usermod -o -u "${UID}" -g "${GNAME}" -G supervisor,docker "${UNAME}" && \
    if [ "${GNAME}" != "mdc" ] && getent group mdc >/dev/null 2>&1; then \
      groupdel mdc || true; \
    fi && \
    if getent group mdc-orig >/dev/null 2>&1; then \
      groupdel mdc-orig || true; \
    fi && \
    echo "${UNAME} ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/mdc-user && \
    chmod 0440 /etc/sudoers.d/mdc-user && \
    mkdir -p "/home/${UNAME}/${MDC_REPO_ROOT}" && \
    { \
      echo "export MDC_COMPOSE_PROJECT_NAME=${MDC_COMPOSE_PROJECT_NAME}"; \
      echo "export PLAYWRIGHT_MCP_PORT=9001"; \
      echo "export PLAYWRIGHT_MCP_BROWSER=chromium"; \
    } >> "/home/${UNAME}/env.sh" && \
    echo "export MDC_COMPOSE_PROJECT_NAME=${MDC_COMPOSE_PROJECT_NAME}" >> /root/env.sh && \
    chown -R "${UID}:${GID}" "/home/${UNAME}" /var/lib/redis /data /usr/src/app

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# 環境変数（ベースの /home/mdc を指す値を実ユーザーで上書きする）
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# provision-mise-runtime.sh（mise ツールの入れ直し）が参照する compose プロジェクト名
ENV MDC_COMPOSE_PROJECT_NAME=${MDC_COMPOSE_PROJECT_NAME}

# dev-hub 固有: workloads/supervisord/conf.d/playwright-mcp.conf が %(ENV_PLAYWRIGHT_MCP_PORT)s を使う。
# supervisord は未定義の ENV を参照すると設定の読み込みに失敗するため、ここで定義する。
# 9000番台: Private services（container-internal only、EXPOSE しない）
ENV PLAYWRIGHT_MCP_PORT=9001
ENV PLAYWRIGHT_MCP_BROWSER=chromium

ENV JAVA_HOME="/home/${UNAME}/.sdkman/candidates/java/current"
ENV PATH="/home/${UNAME}/.sdkman/candidates/java/current/bin:/home/${UNAME}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

WORKDIR /home/${UNAME}/${MDC_REPO_ROOT}

# ENTRYPOINT ["/init"]（s6-overlay）と EXPOSE はベースから引き継ぐ。
# /init（s6-overlay）は root で起動する必要があるため、最後の USER は root のままにする（DL3002）。
# 公開ポートは docker-compose.yml の ports が正本。
