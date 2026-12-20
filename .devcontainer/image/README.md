# 完成品イメージ（1層目）

このディレクトリの `devcontainer.json` が、完成品イメージ＝「公開ベース `ghcr.io/monolithic-dev-container/base` ＋ このリポジトリで使う Feature」の定義です。Feature を入れられるのは `devcontainer build` だけなので、完成品はこのファイルから `devcontainer build` で作り、2層目（`../Dockerfile`）が `FROM ${MDC_IMAGE}` で使います。2層目から先（ユーザーの付け替え、dev-hub 固有の設定、`./bin/dc build` → `up` → `post-attach.sh`）は、どちらの完成品でも同じです。

## 組み立てる場所：手元ビルドと事前ビルド

| | 手元ビルド | 事前ビルド |
| --- | --- | --- |
| 誰が作るか | 各マシンが `devcontainer build` する | CI（`.github/workflows/mdc-image.yml`）が作って、このリポジトリの GHCR に置く |
| 各マシンですること | ビルドする（Dev Container CLI か npx が要る） | `docker pull` するだけ |
| `MDC_IMAGE` の値 | `mdc-features:local`（既定値） | CI の実行結果に出る `ghcr.io/…/mdc-features@sha256:<digest>` |
| 使える経路 | Mac の VS Code、Linux VM | Mac の VS Code、Linux VM、k8s の Pod（Pod は完成品をそのまま使う） |

### org（リポジトリ）で選ぶ：事前ビルドするか

リポジトリか org の Actions の変数 `MDC_PREBUILD` で選びます。

- `true`：`main` で `.devcontainer/image/` が変わったとき（と手動実行のとき）に、CI が amd64・arm64 の完成品を作って置きます。実行結果の Summary に、各マシンで使う `MDC_IMAGE` の値（Index Digest 付きの名前）が出ます。
- 未設定（`true` 以外）：CI は何もしません。各マシンが手元ビルドします。

### マシンで選ぶ：どちらの完成品を使うか

`.devcontainer/host-scripts/prepare-mdc-image.sh`（`pre-build.sh` から呼ばれる）が、次の強い順に `MDC_IMAGE` を決めて `.devcontainer/.env` に書きます。

1. 環境変数 `MDC_IMAGE`
2. `.devcontainer/mdc-image`（このマシンだけの設定。git 管理外。値を1行書く）
3. 既定値 `mdc-features:local`

`mdc-features:local` なら手元ビルドし、それ以外は digest 付きの名前だけを受け付けて `docker pull` します。

## 経路ごとの並び

- **Mac の VS Code**：「Reopen in Container」で `initializeCommand`（`pre-build.sh`）が上のとおり完成品を用意し、続けて2層目をビルドします。
- **Linux VM**：今までと同じ並びです。

  ```bash
  ./bin/dc down && WATCH_FILE='.devcontainer/tmp/trigger.flag' ./.devcontainer/host-scripts/pre-build.sh && ./bin/dc build && ./bin/dc up -d && ./bin/dc exec -it dev /bin/bash -c "WATCH_FILE='.devcontainer/tmp/trigger.flag' ./.devcontainer/build/post-attach.sh"
  ```

- **k8s の Pod**：事前ビルドの完成品をそのまま使います（Pod は手元ビルドしません）。合わせるホストのユーザーも bind mount も無いので、2層目（ユーザーの付け替え）は使わず、ベースの固定ユーザー mdc のまま `runAsUser` で動かし、PVC の持ち主は `fsGroup` で合わせます。

## 両方の道をこのマシンで確かめる

`.devcontainer/host-scripts/verify-mdc-image-choice.sh` が、手元ビルドと事前ビルドを1回ずつ流して確かめます。いま使っている clone とコンテナには触りません（一時フォルダの clone を、別の compose プロジェクト名 `mdc-verify--mdc` と別のポート（code-server は 4335）で起動し、終わったら止めて消します）。

```bash
./.devcontainer/host-scripts/verify-mdc-image-choice.sh
```

引数を省くと、GHCR の `mdc-features:latest` の digest を調べて事前ビルドの値に使います。値を決めて流すときは、digest 付きの名前を引数に渡します。CI（`devcontainer.yml` の `image-choice`）も同じスクリプトを amd64・arm64 で流しています。

## 実行時に変える値

Feature のポートなどは、コンテナの環境変数で起動時に変えられます（例：code-server の `MDC_CODE_SERVER_PORT`、既定 4035）。`devcontainer.json` の `containerEnv` などは Compose では効かないので、`docker-compose.yml` の `environment` に書きます。

## Feature を増やす・版を上げる

`devcontainer.json` の `features` を書き換えます。`devcontainer-lock.json` は、手元で `devcontainer build --config .devcontainer/image/devcontainer.json …` を流すと作られ、Feature を digest で固定します。作られたらコミットします。
