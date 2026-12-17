#!/usr/bin/env bash
# Bootstrap loader for a pinned host's initial users dry-run.
set +x
set -euo pipefail

STAGE0_PATH=/usr/sbin:/usr/bin:/sbin:/bin
STAGE0_STORE=/root/.git-credentials
STAGE0_SOCKET=

stage0_die() { printf 'Stage 0: %s\n' "$*" >&2; exit 1; }

stage0_usage() {
  printf '%s\n' 'Usage: bash stage0.sh <core-url> <core-full-sha> <realm-url> <realm-full-sha> <host> <github-user>'
}

stage0_repository_path() {
  local url="$1" owner='[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?'
  local repo='[A-Za-z0-9._-]{1,100}'
  [[ "$url" =~ ^https://github\.com/($owner)/($repo)\.git$ ]] || return 1
  case "${BASH_REMATCH[3]}" in
    .|..|*.[gG][iI][tT]) return 1 ;;
  esac
  printf '%s\n' "${url#https://github.com/}"
}

stage0_parse_args() {
  [[ "$#" == 6 ]] || { stage0_usage >&2; return 1; }
  STAGE0_CORE="$(stage0_repository_path "$1")" ||
    stage0_die "invalid core URL; use https://github.com/owner/repository.git"
  STAGE0_REALM="$(stage0_repository_path "$3")" ||
    stage0_die "invalid realm URL; use https://github.com/owner/repository.git"
  if (shopt -s nocasematch; [[ "$STAGE0_CORE" == "$STAGE0_REALM" ]]); then
    stage0_die "core and realm must be different repositories"
  fi
  [[ "$2" =~ ^[0-9a-f]{40}$ && "$4" =~ ^[0-9a-f]{40}$ ]] ||
    stage0_die "core and realm revisions must be full 40-character commit SHAs"
  [[ "$5" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] ||
    stage0_die "invalid host declaration name"
  [[ "$6" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ ]] ||
    stage0_die "invalid GitHub username"
  STAGE0_USER="$6"
}

stage0_git() {
  env -i PATH="$STAGE0_PATH" LC_ALL=C GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 git \
    -c core.hooksPath=/dev/null -c protocol.allow=never -c protocol.https.allow=always \
    -c http.followRedirects=false "$@"
}

stage0_credential_git() {
  local helper="$1"
  shift
  stage0_git -c credential.useHttpPath=true -c "credential.username=$STAGE0_USER" \
    -c credential.helper= -c "credential.helper=$helper" "$@"
}

stage0_auth_git() {
  stage0_credential_git "cache --timeout=300 --socket=$STAGE0_SOCKET" "$@"
}

stage0_store_git() {
  stage0_credential_git "store --file=$STAGE0_STORE" "$@"
}

stage0_credential_input() {
  printf 'protocol=https\nhost=github.com\npath=%s\nusername=%s\n' "$1" "$STAGE0_USER"
  if [[ "$#" == 2 ]]; then printf 'password=%s\n' "$2"; fi
  printf '\n'
}

stage0_stored_pat() {
  local response key value
  export -n response value
  response="$(stage0_credential_input "$1" | stage0_store_git credential fill 2>/dev/null)" || return 1
  while IFS='=' read -r key value; do
    if [[ "$key" == password && "$value" =~ ^github_pat_[A-Za-z0-9_]+$ ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  done <<<"$response"
  return 1
}

stage0_read_pat() {
  local stage0_pat
  export -n stage0_pat
  printf 'GitHub fine-grained read-only PAT for the selected repositories: ' >&2
  IFS= read -rs stage0_pat </dev/tty || stage0_die "could not read the PAT from the terminal"
  printf '\n' >&2
  [[ "$stage0_pat" =~ ^github_pat_[A-Za-z0-9_]+$ ]] || stage0_die "expected a fine-grained GitHub PAT"
  printf '%s\n' "$stage0_pat"
}

stage0_check_store() {
  if [[ -e "$STAGE0_STORE" || -L "$STAGE0_STORE" ]]; then
    [[ -f "$STAGE0_STORE" && ! -L "$STAGE0_STORE" &&
       "$(stat -c '%u:%g:%a:%h' -- "$STAGE0_STORE")" == 0:0:600:1 ]] ||
      stage0_die "credential store must be a regular, nonlinked root:root 0600 file: $STAGE0_STORE"
  fi
}

stage0_save_pat() {
  stage0_credential_input "$1" "$2" | stage0_store_git credential approve || return 1
  [[ "$(stage0_stored_pat "$1")" == "$2" ]] ||
    stage0_die "could not verify the saved credential for $1"
}

stage0_clear_cache() {
  if [[ -n "$STAGE0_SOCKET" ]]; then
    stage0_git credential-cache --socket "$STAGE0_SOCKET" exit >/dev/null 2>&1 || true
    rm -f -- "$STAGE0_SOCKET"
    rmdir -- "${STAGE0_SOCKET%/*}" 2>/dev/null || true
    STAGE0_SOCKET=
  fi
}

stage0_require_secure_dir() {
  local dir="$1" owner mode
  [[ -d "$dir" && ! -L "$dir" ]] || stage0_die "unsafe directory: $dir"
  read -r owner mode < <(stat -c '%u %a' -- "$dir")
  [[ "$owner" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] &&
    (( (8#$mode & 8#022) == 0 )) || stage0_die "directory must be root-owned and not writable by others: $dir"
}

stage0_checkout() {
  local url="$1" commit="$2" dest="$3" entries
  stage0_git init --quiet --template='' "$dest" || return 1
  stage0_git -C "$dest" remote add origin "$url" || return 1
  stage0_auth_git -C "$dest" fetch --quiet --no-tags --depth=1 origin "$commit" ||
    stage0_die "could not fetch the pinned commit for $url; check repository access or rotate the saved PAT"
  [[ "$(stage0_git -C "$dest" rev-parse --verify FETCH_HEAD)" == "$commit" ]] ||
    stage0_die "fetched commit differs from the requested commit for $url"
  entries="$(stage0_git -C "$dest" ls-tree -r "$commit")" || return 1
  if grep -Eq '^(120000|160000) ' <<<"$entries"; then
    stage0_die "stage 0 does not accept symlinks or submodules in $url"
  fi
  stage0_git -C "$dest" checkout --quiet --detach "$commit" || return 1
  [[ "$(stage0_git -C "$dest" rev-parse --verify HEAD)" == "$commit" ]] ||
    stage0_die "checked-out commit differs from the requested commit for $url"
}

stage0_fetch_release() {
  local core_sha="$1" realm_sha="$2" release="$3" stage0_core_pat stage0_realm_pat enroll=no
  export -n stage0_core_pat stage0_realm_pat

  if ! stage0_core_pat="$(stage0_stored_pat "$STAGE0_CORE")" ||
     ! stage0_realm_pat="$(stage0_stored_pat "$STAGE0_REALM")"; then
    stage0_core_pat="$(stage0_read_pat)" || return 1
    stage0_realm_pat="$stage0_core_pat"
    enroll=yes
  fi

  # Only the temporary native cache is used during network access. Git may
  # automatically approve or reject credentials on a transport operation.
  stage0_credential_input "$STAGE0_CORE" "$stage0_core_pat" | stage0_auth_git credential approve || return 1
  stage0_credential_input "$STAGE0_REALM" "$stage0_realm_pat" | stage0_auth_git credential approve || return 1
  stage0_checkout "https://github.com/$STAGE0_CORE" "$core_sha" "$release/hce" >&2 || return 1
  stage0_checkout "https://github.com/$STAGE0_REALM" "$realm_sha" "$release/ops" >&2 || return 1
  stage0_clear_cache

  if [[ "$enroll" == yes ]]; then
    stage0_save_pat "$STAGE0_CORE" "$stage0_core_pat" || return 1
    stage0_save_pat "$STAGE0_REALM" "$stage0_realm_pat" || return 1
    stage0_check_store
  fi
}

stage0_validate_users() {
  local release="$1" host="$2"
  [[ -f "$release/ops/hosts/$host/modules.conf" ]] ||
    stage0_die "host is not declared at the pinned realm revision: $host"
  env -i PATH="$STAGE0_PATH" LC_ALL=C HCE_CORE_DIR="$release/hce" \
    HCE_REALM_DIR="$release/ops" HCE_HOST="$host" /bin/bash "$release/ops/bootstrap.sh" users --dry-run >&2
}

stage0_main() (
  if [[ "$#" == 1 && ( "$1" == --help || "$1" == -h ) ]]; then
    stage0_usage
    return
  fi
  export LC_ALL=C
  stage0_parse_args "$@" || return 1
  local core_sha="$2" realm_sha="$4" host="$5" base=/opt/yellowlemon-bootstrap release ready=no
  export PATH="$STAGE0_PATH"
  [[ "$EUID" == 0 && -f /etc/debian_version ]] || stage0_die "run as root on Debian"
  umask 077
  ulimit -c 0 || exit 1
  cd / || exit 1

  stage0_require_secure_dir /
  stage0_require_secure_dir /opt
  stage0_require_secure_dir /run
  stage0_require_secure_dir /root
  stage0_check_store
  if [[ ! -x /usr/bin/git || ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
    apt-get update >&2 || exit 1
    apt-get install -y --no-install-recommends git ca-certificates >&2 || exit 1
  fi
  if [[ ! -e "$base" && ! -L "$base" ]]; then
    mkdir -m 0700 -- "$base" || exit 1
  fi
  stage0_require_secure_dir "$base"
  release="$(mktemp -d "$base/$host.XXXXXX")" || exit 1
  trap 'stage0_clear_cache; if [[ "$ready" == no ]]; then rm -rf -- "$release"; fi' EXIT
  local cache
  cache="$(mktemp -d /run/$host-stage0.XXXXXX)" || exit 1
  STAGE0_SOCKET="$cache/socket"
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP

  stage0_fetch_release "$core_sha" "$realm_sha" "$release" || exit 1

  printf 'Pinned checkouts: %s\n' "$release" >&2
  stage0_validate_users "$release" "$host" || exit 1
  ready=yes
  printf '%s\n' "$release"
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  stage0_main "$@"
fi
