# 暗号化ディレクトリ（crypt-tools）の使い方

リポジトリの中に、許可した人だけが読めるディレクトリを置く仕組みである。中身は gocryptfs で暗号化したまま Git に入り、読み書きするときだけ平文が見える。鍵は GitHub に登録した SSH 公開鍵で配るので、鍵やパスワードをリポジトリにもイメージにも置かない。

## 全体の形

1 つの暗号化ディレクトリは、共通の名前 `<name>` を持つ 4 つのもので成り立つ。

| もの | 中身 | Git |
| --- | --- | --- |
| `<name>.encrypted/` | 暗号化された本体（gocryptfs） | 入れる |
| `<name>.masterkey.age` | マスターキーを、読める人の SSH 公開鍵あてに age で暗号化したもの | 入れる |
| `<name>.users` | 読める人の一覧（GitHub ユーザー名か、`.secret-config/groups.yml` のグループ名） | 入れる |
| `<name>.plain/` | 平文が見える場所（マウント先） | 入れない（`.gitignore` 済み） |

```text
  <name>.plain/   ── gocryptfs（FUSE）──▶  <name>.encrypted/
  読み書きする側                            Git に入る側
        ▲
        │ 開くにはマスターキーが要る
  <name>.masterkey.age ── age ──▶ 自分の SSH 秘密鍵（~/.ssh/id_ed25519 など）で復号
```

`.plain/` に書いたものは、その場で `.encrypted/` へ暗号化される。`.plain/` そのものはディスクに平文を残さない。

## DevContainer の中での動き

DevContainer の中では、`.plain/` を開くだけでマウントされる（アクセス駆動マウント）。手でマウントする必要は無い。

1. コンテナ起動時に、ベースイメージの `autofs-setup` がリポジトリ内の `*.encrypted` を探し、autofs のマップ（`/etc/auto.crypt-direct`）を作る
2. `.plain/` を開くと、automount がベースイメージの `mount.gocryptfs` を呼ぶ。`mount.gocryptfs` は、パスから利用者を決め、その人の `~/.ssh` の秘密鍵で `.masterkey.age` を復号してマウントする
3. 使われなくなったマウントは、supervisord の `crypt-mount-reaper` が一定間隔（既定 300 秒）で回収する。外れた `.plain/` は、次に開いたときにまたマウントされる

同時にマウントできる数には上限がある（既定 100 件、`/etc/crypt-mount-ceiling` に数値を書けば変えられる）。gocryptfs は 1 マウントごとに十数スレッドを常駐させるので、上限が無いと、リポジトリ全体を走査するツールが 1 回動いただけでコンテナのプロセス数の上限（`pids_limit: 4096`）を使い切る。上限に達すると、いちばん古いマウントを外してから新しいものを通す。

### autofs を使うための前提

autofs はコンテナではなく、Docker を動かしているカーネルの機能を使う。macOS の Docker 環境（Linux VM）では読み込まれていないことがあるので、`initializeCommand` から `.devcontainer/host-scripts/load-autofs-module.sh` が読み込む。この処理は特権コンテナから Docker の VM へ入り、`modprobe autofs4` を実行する。

読み込めなかった場合は、起動は止めず、アクセス駆動マウントだけが無効になる。そのときは下の「手でマウントする」を使う。

## コマンド

| コマンド | すること |
| --- | --- |
| `bin/crypt-setup <name>` | 新しい暗号化ディレクトリを作る |
| `bin/crypt-mount <name>` | 手でマウントする（5 分使わなければ自分で外れる。`CRYPT_IDLE` で変更可） |
| `bin/crypt-umount <name>` | 手で外す |
| `bin/crypt-with <name> -- <cmd>` | 1 件だけマウントしてコマンドを実行し、終わったら外す |
| `bin/crypt-status` | いまのマウントと autofs の状態を表示する |
| `bin/crypt-umount-all [--force] [文字列]` | gocryptfs のマウントをまとめて外す |
| `bin/crypt-rekey <name>` | `.users` を変えたあと、`.masterkey.age` の宛先を作り直す |
| `bin/crypt-rewrap <name>` | 旧 `crypt-setup` で作ったものを包み直す（下の「旧版で作ったもの」） |
| `scripts/mount-all.sh <dir>` | `<dir>` 直下をまとめてマウントする（既定で 20 件まで、`CRYPT_MAX_MOUNTS`） |

## 使い方

### 読み書きする

```bash
ls path/to/dir.plain/          # DevContainer の中なら、これでマウントされる
vim path/to/dir.plain/note.md

git add path/to/dir.encrypted/
git commit -m 'docs: update confidential notes'
```

### 新しく作る

```bash
cat > path/to/dir.users <<'EOF'
primary          # .secret-config/groups.yml のグループ名
EOF

bin/crypt-setup path/to/dir

git add path/to/dir.encrypted/ path/to/dir.masterkey.age path/to/dir.users
git commit -m 'feat: add encrypted directory'
```

作った直後は autofs のマップに載っていないので、`bin/crypt-mount` で開くか、マップを作り直す。

```bash
sudo env PATH="/command:$PATH" /etc/s6-overlay/scripts/autofs-setup.sh
sudo env PATH="/command:$PATH" s6-svc -r /run/service/autofs-daemon
```

`env PATH="/command:$PATH"` は外さない。sudo が PATH を差し替えると、s6-overlay のコマンドがある `/command` が落ちて失敗する。

### 既存のディレクトリを暗号化ディレクトリへ移す

```bash
bin/crypt-setup path/to/dir     # path/to/dir.users を先に作っておく
bin/crypt-mount path/to/dir
cp -a path/to/dir/. path/to/dir.plain/
git rm -r path/to/dir/
git add path/to/dir.encrypted/ path/to/dir.masterkey.age path/to/dir.users
```

### 読める人を変える

`crypt-rekey` を打つ人も、読める人に含まれている必要がある（マスターキーを一度復号するため）。

```bash
vim path/to/dir.users
bin/crypt-rekey path/to/dir
git add path/to/dir.masterkey.age path/to/dir.users
```

### たくさんのディレクトリを横断して読む

`crypt-with` で 1 件ずつ通す。まとめてマウントすると、プロセス数の上限を使い切る。

```bash
find archives -name '*.encrypted' | sed 's/\.encrypted$//' | while read -r d; do
  bin/crypt-with "$d" -- grep -rn 'keyword' "$d.plain"
done
```

### 手でマウントする（autofs が使えないとき・DevContainer の外）

```bash
bin/crypt-mount path/to/dir
bin/crypt-umount path/to/dir
```

DevContainer の外では、age・gocryptfs・FUSE（Linux は `fuse3`、macOS は macFUSE）が要る。

## 旧版で作ったもの（包み直し）

以前の `bin/crypt-setup` は、`gocryptfs.conf` の中でマスターキーを包むパスワードに、スクリプトに書いた固定の文字列を使っていた。gocryptfs は `-masterkey` で初期化しても、マスターキーをこのパスワードで包んで保存する。そのため、固定の文字列を知っている人は、age の秘密鍵なしにマウントできた。このリポジトリは公開されているので、その文字列は誰でも読める。

今の `crypt-setup` は毎回ランダムなパスワードを使い、保存しない。旧版で作ったものは、`crypt-rewrap` で包み直す。データは再暗号化しない。変わるのは `gocryptfs.conf` だけである。

```bash
bin/crypt-rewrap path/to/dir
git add path/to/dir.encrypted/gocryptfs.conf
```

`crypt-rewrap` は次の 3 つを確かめ、どれかに失敗したら `gocryptfs.conf` を元に戻して止まる。

1. 固定の文字列で開ける（対象であることの確認）。開けなければ何もせずに終わる
2. 包み直したあと、`.masterkey.age` から復号したマスターキーで開いたファイル名の一覧が、1 で見た一覧と一致する
3. 包み直したあと、固定の文字列では開けない

包み直しても、Git の履歴には古い `gocryptfs.conf` が残る。履歴から取り出した古い `gocryptfs.conf` と固定の文字列があれば、その時点の暗号文は開ける。履歴ごと守る必要があるなら、マスターキーを作り直して中身を新しい暗号化ディレクトリへ移す。

## うまくいかないとき

| 症状 | 確かめること |
| --- | --- |
| `Failed to decrypt master key` | `<name>.users` に自分（または自分のグループ）がいるか。`https://github.com/<自分>.keys` に公開鍵が出るか。対応する秘密鍵が `~/.ssh/` にあるか |
| `.plain/` が空に見える | `bin/crypt-status` でマウントされているか。作った直後なら、上の手順でマップを作り直す。作り直した直後は automount が全件を登録し終えるまで数十秒かかる |
| `.plain/` が開けない（`No such file or directory`） | `/var/log/crypt-mount-ceiling.log` に上限の記録が出ていないか。`bin/crypt-status` の `autofs` の欄で、カーネルの autofs と automount が動いているか |
| `mountpoint is not empty` | autofs が管理している `.plain/` へ手でマウントしようとしている。開くだけでよい |
| 外せない（使用中） | `.plain/` のファイルを開いているプロセスを閉じる。どうしても外すなら `bin/crypt-umount-all --force <name>`（書き込み中のデータを失うことがある） |
| `crypt-umount-all` が何も外さないのに `mount` に `.plain` が出る | 残っているのは autofs の待機用マウント（種別 `autofs`）で、正常である。開けばまたマウントされる |
