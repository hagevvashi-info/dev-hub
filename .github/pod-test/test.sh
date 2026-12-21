#!/usr/bin/env bash
# Pod の完成品（mdc-pod:test）を kind のクラスタに Pod として置き、外から使えるかを確かめる。
#   1. Pod が起動し、SSH（2222）で公開鍵を使って mdc として入れる
#   2. code-server（4035）の /healthz が返る
#   3. mdc がワークスペース（PVC）に書ける
#   4. Pod を作り直しても、ワークスペースの中身とホスト鍵が残る（known_hosts を厳しく照合して入り直す）
#   5. 起動が最後まで通った（ベースの mdc-check-startup。s6 のサービスと supervisord のプログラムが全部動いている）
# 前提: kind のクラスタがあり、kubectl がそこを向いている。mdc-pod:test が kind に load 済み。
set -euo pipefail

WORK="$(mktemp -d)"
PF_PID=""
cleanup() {
  [ -n "${PF_PID}" ] && kill "${PF_PID}" 2>/dev/null || true
  # 流し直せるように、この試験が作ったものを消す（Secret が残ると次の create が AlreadyExists で落ちる）
  kubectl delete -f "$(dirname "$0")/pod.yaml" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl delete secret mdc-sshd --ignore-not-found >/dev/null 2>&1 || true
  rm -rf "${WORK}"
}
trap cleanup EXIT

fail() {
  echo "FAIL: $*" >&2
  # sshd が鍵を拒んだ理由（StrictModes など）は sshd の標準エラーのログにだけ出る
  kubectl exec mdc -- sh -c 'ls -la /etc/mdc-sshd/ ; tail -n 50 /var/log/supervisor/sshd-error.log' >&2 || true
  cat "${WORK}/pf.log" >&2 || true
  kubectl describe pod mdc >&2 || true
  kubectl logs mdc --tail=200 >&2 || true
  exit 1
}

ssh-keygen -q -t ed25519 -N '' -f "${WORK}/id"
kubectl create secret generic mdc-sshd --from-file=authorized_keys="${WORK}/id.pub" --dry-run=client -o yaml | kubectl apply -f -

start_pod() {
  kubectl apply -f "$(dirname "$0")/pod.yaml"
  kubectl wait --for=condition=Ready pod/mdc --timeout=300s || fail "the Pod did not become Ready"
  kubectl port-forward pod/mdc 12222:2222 14035:4035 >"${WORK}/pf.log" 2>&1 &
  PF_PID=$!
  # port-forward が待ち受けを始めるまで待つ。先に終わっていたら（ポートの取り合いなど）そこで止める
  local i=0
  until grep -q 'Forwarding from 127.0.0.1:14035' "${WORK}/pf.log" 2>/dev/null; do
    kill -0 "${PF_PID}" 2>/dev/null || fail "kubectl port-forward stopped"
    i=$((i + 1))
    [ "${i}" -lt 50 ] || fail "kubectl port-forward did not start listening"
    sleep 0.2
  done
}

stop_pod() {
  kill "${PF_PID}" 2>/dev/null || true
  PF_PID=""
  kubectl delete pod mdc --wait=true
}

# ssh に known_hosts を渡す。1回目は受け入れて記録し、2回目以降は記録と違えば拒む
ssh_mdc() {
  ssh -i "${WORK}/id" -p 12222 -o BatchMode=yes -o ConnectTimeout=5 \
    -o UserKnownHostsFile="${WORK}/known_hosts" -o StrictHostKeyChecking="${STRICT}" \
    mdc@127.0.0.1 "$@"
}

wait_ssh() {
  local i=0
  until ssh_mdc true 2>"${WORK}/ssh.err"; do
    i=$((i + 1))
    if [ "${i}" -ge 60 ]; then
      cat "${WORK}/ssh.err" >&2
      fail "could not log in over SSH"
    fi
    sleep 2
  done
}

check_startup() {
  kubectl exec mdc -- mdc-check-startup || fail "the start did not finish (mdc-check-startup)"
  echo "PASS: the start finished (mdc-check-startup)"
}

wait_healthz() {
  local i=0
  until curl -fsS http://127.0.0.1:14035/healthz >/dev/null 2>&1; do
    i=$((i + 1))
    [ "${i}" -lt 60 ] || fail "code-server /healthz did not answer"
    sleep 2
  done
}

# --- 1回目 ---
start_pod
STRICT=accept-new
wait_ssh
test "$(ssh_mdc id -un)" = mdc || fail "logged in as someone other than mdc"
test "$(ssh_mdc id -u)" = 10000 || fail "mdc is not UID 10000"
echo "PASS: SSH login with the key from the Secret, as mdc (UID 10000)"
wait_healthz
echo "PASS: code-server /healthz answers"
check_startup
ssh_mdc 'echo kept > ~/ws/persist.txt && test -w ~/ws' || fail "mdc cannot write to the workspace"
echo "PASS: mdc writes to the workspace (PVC)"

# --- Pod を作り直す ---
stop_pod
start_pod
STRICT=yes
wait_ssh
echo "PASS: the host key did not change after the Pod was recreated"
test "$(ssh_mdc 'cat ~/ws/persist.txt')" = kept || fail "the workspace did not survive the Pod"
echo "PASS: the workspace survived the Pod"
wait_healthz
echo "PASS: code-server /healthz answers after the Pod was recreated"
check_startup
