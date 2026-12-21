#!/usr/bin/env bash
# shellcheck disable=SC2094  # files are only read in these loops
# Writes the mounts that share host repositories with the MDC container, from
# .devcontainer/config/repos/shared-repos.conf (and shared-repos.local.conf):
#   .devcontainer/docker-compose.repos.yml   compose overlay: one bind mount per root, at the
#                                            same absolute path, and a named volume per masked path
#   .devcontainer/tmp/repos-mounts.json      read at start by the host-repos Feature
#
# Usage (on the host, at the repository root or anywhere in it):
#   generate-repos-mounts.sh               write both files
#   generate-repos-mounts.sh --check       exit 1 when the files differ from what the config gives
#   generate-repos-mounts.sh --startup     for pre-build.sh: write the files only when they are
#       missing. When they exist and differ, leave them as they are and write the difference to
#       .devcontainer/tmp/repos-mounts.stale, so that a new node_modules on the host does not make
#       VS Code recreate a running container. Run without options to apply the change.
#   generate-repos-mounts.sh --add-root PATH
#       add a repository (a directory with .git) or a directory of repositories to
#       shared-repos.local.conf, then write both files
#
# Runs with the bash of macOS (3.2) and needs no jq: no associative arrays, no mapfile.
set -euo pipefail
set -f   # config words are not globs

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" &>/dev/null && pwd)
REPOSITORY_ROOT=$(cd "${SCRIPT_DIR}/../.." &>/dev/null && pwd)
CONF="${REPOSITORY_ROOT}/.devcontainer/config/repos/shared-repos.conf"
LOCAL_CONF="${REPOSITORY_ROOT}/.devcontainer/config/repos/shared-repos.local.conf"
OUT_COMPOSE="${REPOSITORY_ROOT}/.devcontainer/docker-compose.repos.yml"
OUT_JSON="${REPOSITORY_ROOT}/.devcontainer/tmp/repos-mounts.json"
STALE="${REPOSITORY_ROOT}/.devcontainer/tmp/repos-mounts.stale"

die() { echo "generate-repos-mounts: ERROR: $*" >&2; exit 1; }
say() { echo "generate-repos-mounts: $*"; }

MODE="write"
ADD_ROOT=""
case "${1:-}" in
  "") ;;
  --check) MODE=check ;;
  --startup) MODE=startup ;;
  --add-root) [ -n "${2:-}" ] || die "usage: --add-root <absolute path>"; ADD_ROOT="$2" ;;
  *) die "usage: $(basename "$0") [--check | --startup | --add-root <absolute path>]" ;;
esac

case "$(uname -s)" in
  Darwin) HOST_OS=mac ;;
  Linux) HOST_OS=linux ;;
  *) HOST_OS=other ;;
esac
UNAME_IN="$(whoami)"
CONTAINER_HOME="/home/${UNAME_IN}"
LINK_ROOT="${CONTAINER_HOME}/repos"
HOST_HOME="$(cd "${HOME}" && pwd -P)"

expand_home() {
  local v="$1"
  v="${v//\$\{HOME\}/${HOST_HOME}}"
  v="${v//\$HOME/${HOST_HOME}}"
  printf '%s' "${v%/}"
}

# A root may not be the home itself, ~/repos, or anything under ~/repos.
check_root_path() {
  case "$1" in
    /*) ;;
    *) die "$2: the path must be absolute (got: $1)" ;;
  esac
  [ "$1" != "${HOST_HOME}" ] || die "$2: the home directory itself cannot be a root"
  case "$1/" in
    "${HOST_HOME}/repos/"*) die "$2: ${HOST_HOME}/repos and paths under it hold only links in the container and cannot be roots" ;;
  esac
}

# ---------------------------------------------------------------- --add-root
if [ -n "${ADD_ROOT}" ]; then
  [ -d "${ADD_ROOT}" ] || die "--add-root: ${ADD_ROOT} is not a directory"
  path="$(cd "${ADD_ROOT}" && pwd -P)"
  check_root_path "${path}" "--add-root"
  if [ -e "${path}/.git" ]; then kind=repo; else kind=workspace; fi
  name="$(basename "${path}" | tr -c 'A-Za-z0-9._\n-' '-')"
  case "${path}/" in "${HOST_HOME}/"*) shown="\${HOME}/${path#"${HOST_HOME}"/}" ;; *) shown="${path}" ;; esac
  if [ ! -f "${LOCAL_CONF}" ]; then
    printf '%s\n' "# Roots of this machine only (git ignores this file). Format: see shared-repos.conf." > "${LOCAL_CONF}"
  fi
  printf 'root  %s  %s  any  %s\n' "${name}" "${kind}" "${shown}" >> "${LOCAL_CONF}"
  say "added to $(basename "${LOCAL_CONF}"): root ${name} ${kind} any ${shown}"
fi

# ---------------------------------------------------------------- read the config
[ -f "${CONF}" ] || die "${CONF} not found"
TMPD="$(mktemp -d)"
trap 'rm -rf "${TMPD}"' EXIT
: > "${TMPD}/roots.raw"      # name<TAB>prio<TAB>order<TAB>kind<TAB>path<TAB>opts
: > "${TMPD}/excl_path"      # rel<TAB>marker
: > "${TMPD}/excl_glob"      # name<TAB>depth
order=0
for file in "${CONF}" "${LOCAL_CONF}"; do
  [ -f "${file}" ] || continue
  lineno=0
  while IFS= read -r line || [ -n "${line}" ]; do
    lineno=$((lineno + 1))
    line="${line%%[[:space:]]#*}"
    case "${line}" in \#*) continue ;; esac
    # shellcheck disable=SC2086
    set -- ${line}
    [ $# -gt 0 ] || continue
    where="$(basename "${file}"):${lineno}"
    case "$1" in
      root)
        [ $# -ge 5 ] || die "${where}: root <name> <repo|workspace> <linux|mac|any> <host path> [ensure] [nolink]"
        case "$3" in repo|workspace) ;; *) die "${where}: kind must be repo or workspace (got: $3)" ;; esac
        case "$4" in
          any) prio=1 ;;
          linux|mac) [ "$4" = "${HOST_OS}" ] || continue; prio=2 ;;
          *) die "${where}: OS must be linux, mac or any (got: $4)" ;;
        esac
        [[ "$2" =~ ^[A-Za-z0-9._-]+$ ]] || die "${where}: a name may contain only letters, digits and . _ - (got: $2)"
        opts=""
        for o in "${@:6}"; do
          case "${o}" in ensure|nolink) opts="${opts} ${o}" ;; *) die "${where}: unknown option ${o}" ;; esac
        done
        order=$((order + 1))
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$2" "${prio}" "${order}" "$3" "$(expand_home "$5")" "${opts}" >> "${TMPD}/roots.raw"
        ;;
      exclude_path)
        [ $# -ge 2 ] && [ $# -le 3 ] || die "${where}: exclude_path <path in a repository> [marker file]"
        case "$2" in /*|*..*) die "${where}: exclude_path takes a relative path without .. (got: $2)" ;; esac
        printf '%s\t%s\n' "${2%/}" "${3:-}" >> "${TMPD}/excl_path"
        ;;
      exclude_glob)
        [ $# -eq 3 ] && [[ "$3" =~ ^[0-9]+$ ]] || die "${where}: exclude_glob <directory name> <depth>"
        printf '%s\t%s\n' "$2" "$3" >> "${TMPD}/excl_glob"
        ;;
      *) die "${where}: unknown line: $1" ;;
    esac
  done < "${file}"
done

# ---------------------------------------------------------------- resolve the roots
# Per name: the line for this OS wins over "any"; among equals, the later line wins
# (so the local file can override the shared one).
: > "${TMPD}/roots"          # kind<TAB>name<TAB>path<TAB>link(true|false)
sort -t "$(printf '\t')" -k1,1 -k2,2n -k3,3n "${TMPD}/roots.raw" | awk -F '\t' '{ last[$1] = $0 } END { for (n in last) print last[n] }' \
  | sort -t "$(printf '\t')" -k5,5 > "${TMPD}/roots.chosen"
while IFS=$'\t' read -r name _prio _order kind path opts; do
  check_root_path "${path}" "root ${name}"
  case " ${opts} " in *" ensure "*) mkdir -p "${path}" ;; esac
  if [ ! -d "${path}" ]; then
    say "skip root ${name}: ${path} is not on this host"
    continue
  fi
  path="$(cd "${path}" && pwd -P)"
  check_root_path "${path}" "root ${name}"
  link=true
  case " ${opts} " in *" nolink "*) link=false ;; esac
  printf '%s\t%s\t%s\t%s\n' "${kind}" "${name}" "${path}" "${link}" >> "${TMPD}/roots"
done < "${TMPD}/roots.chosen"

# A root inside another root is already shared by the outer bind mount.
: > "${TMPD}/roots.final"
while IFS=$'\t' read -r kind name path link; do
  if awk -F '\t' -v p="${path}" '$3 != p && index(p "/", $3 "/") == 1 { found = 1 } END { exit found ? 0 : 1 }' "${TMPD}/roots"; then
    say "skip root ${name}: ${path} is inside another root"
    continue
  fi
  printf '%s\t%s\t%s\t%s\n' "${kind}" "${name}" "${path}" "${link}" >> "${TMPD}/roots.final"
done < "${TMPD}/roots"

# ---------------------------------------------------------------- masked paths
: > "${TMPD}/masked.raw"
while IFS=$'\t' read -r kind name path link; do
  if [ "${kind}" = workspace ]; then
    bases="$(find "${path}" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | sort)"
  else
    bases="${path}"
  fi
  while IFS= read -r base; do
    [ -n "${base}" ] || continue
    while IFS=$'\t' read -r rel marker; do
      [ -n "${rel}" ] || continue
      if [ -n "${marker}" ] && [ ! -e "${base}/${marker}" ]; then continue; fi
      echo "${base}/${rel}" >> "${TMPD}/masked.raw"
    done < "${TMPD}/excl_path"
  done <<< "${bases}"
  while IFS=$'\t' read -r gname depth; do
    [ -n "${gname}" ] || continue
    find "${path}" -mindepth 1 -maxdepth "${depth}" -type d -name "${gname}" -prune -print 2>/dev/null >> "${TMPD}/masked.raw" || true
  done < "${TMPD}/excl_glob"
done < "${TMPD}/roots.final"
# Drop duplicates and paths inside another masked path.
sort -u "${TMPD}/masked.raw" | awk '{ for (i = 1; i <= n; i++) if (index($0 "/", kept[i] "/") == 1) next; kept[++n] = $0; print }' > "${TMPD}/masked"

volume_of() {
  # A stable, valid volume name for a path: a short hash and the last two parts.
  local h tail
  h="$(printf '%s' "$1" | cksum | awk '{ print $1 }')"
  tail="$(printf '%s' "$1" | awk -F / '{ print $(NF-1) "-" $NF }' | tr -c 'A-Za-z0-9_.\n-' '-')"
  printf 'repos-mask-%s-%s' "${h}" "${tail}"
}

json_str() {
  local s="${1//\\/\\\\}"
  s="${s//\"/\\\"}"
  printf '"%s"' "${s}"
}

# ---------------------------------------------------------------- write
render() {
  local compose="$1" json="$2" first
  {
    echo "# Written by .devcontainer/host-scripts/generate-repos-mounts.sh from"
    echo "# .devcontainer/config/repos/shared-repos.conf. Do not edit; run that script."
    echo "services:"
    if [ ! -s "${TMPD}/roots.final" ]; then
      echo "  dev: {}"
    else
      echo "  dev:"
      echo "    volumes:"
      while IFS=$'\t' read -r _kind _name path _link; do
        printf '      - type: bind\n        source: %s\n        target: %s\n' "$(json_str "${path}")" "$(json_str "${path}")"
      done < "${TMPD}/roots.final"
      while IFS= read -r m; do
        [ -n "${m}" ] || continue
        printf '      - type: volume\n        source: %s\n        target: %s\n' "$(volume_of "${m}")" "$(json_str "${m}")"
      done < "${TMPD}/masked"
    fi
    if [ -s "${TMPD}/masked" ]; then
      echo "volumes:"
      while IFS= read -r m; do
        [ -n "${m}" ] || continue
        printf '  %s: {}\n' "$(volume_of "${m}")"
      done < "${TMPD}/masked"
    fi
  } > "${compose}"
  {
    printf '{\n  "link_root": %s,\n  "roots": [' "$(json_str "${LINK_ROOT}")"
    first=1
    while IFS=$'\t' read -r kind name path link; do
      home_link=null
      case "${path}/" in
        "${HOST_HOME}/"*) [ "${HOST_HOME}" = "${CONTAINER_HOME}" ] || home_link="$(json_str "${CONTAINER_HOME}/${path#"${HOST_HOME}"/}")" ;;
      esac
      [ "${first}" = 1 ] || printf ','
      first=0
      printf '\n    { "name": %s, "kind": %s, "path": %s, "home_link": %s, "link": %s }' \
        "$(json_str "${name}")" "$(json_str "${kind}")" "$(json_str "${path}")" "${home_link}" "${link}"
    done < "${TMPD}/roots.final"
    printf '\n  ],\n  "masked": ['
    first=1
    while IFS= read -r m; do
      [ -n "${m}" ] || continue
      [ "${first}" = 1 ] || printf ','
      first=0
      printf '\n    { "path": %s, "volume": %s }' "$(json_str "${m}")" "$(json_str "$(volume_of "${m}")")"
    done < "${TMPD}/masked"
    printf '\n  ]\n}\n'
  } > "${json}"
}

render "${TMPD}/compose.yml" "${TMPD}/mounts.json"
mkdir -p "$(dirname "${OUT_JSON}")"

same() { cmp -s "${TMPD}/compose.yml" "${OUT_COMPOSE}" && cmp -s "${TMPD}/mounts.json" "${OUT_JSON}"; }

case "${MODE}" in
  check)
    if same; then say "up to date"; exit 0; fi
    say "out of date; run $(basename "$0") to update"
    diff -u "${OUT_COMPOSE}" "${TMPD}/compose.yml" 2>/dev/null || true
    exit 1
    ;;
  startup)
    if [ -f "${OUT_COMPOSE}" ] && [ -f "${OUT_JSON}" ]; then
      if same; then
        rm -f "${STALE}"
      else
        {
          echo "⚠️  The shared repository mounts on this host have changed since they were written."
          echo "    Run ./.devcontainer/host-scripts/generate-repos-mounts.sh on the host, then reopen"
          echo "    the container (it is recreated) to apply them. Difference:"
          diff -u "${OUT_COMPOSE}" "${TMPD}/compose.yml" || true
        } > "${STALE}"
        say "mounts changed; left as they are (see ${STALE#"${REPOSITORY_ROOT}"/})"
      fi
      exit 0
    fi
    ;;
esac

# Create every masked path on the host as the user, so that Docker does not create it as root.
while IFS= read -r m; do
  [ -n "${m}" ] || continue
  mkdir -p "${m}"
done < "${TMPD}/masked"
cp "${TMPD}/compose.yml" "${OUT_COMPOSE}"
cp "${TMPD}/mounts.json" "${OUT_JSON}"
rm -f "${STALE}"
say "$(wc -l < "${TMPD}/roots.final" | tr -d ' ') roots, $(grep -c . "${TMPD}/masked" || true) masked paths written"
