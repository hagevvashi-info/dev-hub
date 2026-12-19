#!/usr/bin/env bash
#
# code-server を supervisord 配下で起動する。
#
# ~/.secrets/code-server.env（ホストの ~/.secrets を bind mount）があれば、その中の
# 環境変数を読み込んでから code-server を起動する。code-server の中で開いた
# ターミナルや拡張機能（MCP の設定など）が、API トークンなどをリポジトリにも
# イメージにも置かずに使えるようにするためである。
#
# ファイルが無い・読めない・dotenv が無いときは、読み込まずに起動する（止めない）。
# 必須のキーは CODE_SERVER_ENV_REQUIRED_KEYS（カンマ区切り）で指定でき、
# 足りなければログに出すだけで起動は続ける。値そのものはログに出さない。
set -euo pipefail

port="${CODE_SERVER_PORT:-4035}"
env_file="${CODE_SERVER_ENV_FILE:-${HOME}/.secrets/code-server.env}"
env_dir="$(dirname "$env_file")"
required_keys="${CODE_SERVER_ENV_REQUIRED_KEYS:-}"

# supervisord から起動すると mise の shim が PATH に無いことがあるため足す
export PATH="${MISE_DATA_DIR:-/mise}/shims:${PATH}"

start_plain() {
  echo "code-server: starting without env file ($1)"
  exec code-server --bind-addr "0.0.0.0:${port}" --auth password
}

[ -d "$env_dir" ] || start_plain "${env_dir} is missing; is ~/.secrets bind-mounted?"
[ -e "$env_file" ] || start_plain "${env_file} does not exist"
[ -f "$env_file" ] || start_plain "${env_file} is not a regular file"

# 他のユーザーから読めない状態に揃える。揃えられなければ読み込まない
chmod 700 "$env_dir" 2>/dev/null || start_plain "chmod 700 ${env_dir} failed"
chmod 600 "$env_file" 2>/dev/null || start_plain "chmod 600 ${env_file} failed"

command -v dotenv >/dev/null 2>&1 || start_plain "dotenv (dotenv-cli) not found on PATH"

for key in ${required_keys//,/ }; do
  if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "code-server: required key name is invalid: ${key}"
    continue
  fi
  if ! dotenv -e "$env_file" -- sh -c 'eval "v=\${$1:-}"; [ -n "$v" ]' sh "$key"; then
    echo "code-server: required key is missing or empty in ${env_file}: ${key}"
  fi
done

echo "code-server: loading ${env_file}"
exec dotenv -e "$env_file" -- code-server --bind-addr "0.0.0.0:${port}" --auth password
