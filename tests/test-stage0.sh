#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../stage0.sh
source "$TEST_DIR/../stage0.sh"

temp="$(mktemp -d /tmp/stage0-test.XXXXXX)"
trap 'stage0_clear_cache; rm -rf -- "$temp"' EXIT

core_url=https://github.com/fixture-org/core.git
realm_url=https://github.com/fixture-org/realm.git
sha=0000000000000000000000000000000000000000
host=recovery-node
username=fixture-operator

fail_args() {
  local error="$1"
  shift
  if bash "$TEST_DIR/../stage0.sh" "$@" >"$temp/error" 2>&1; then
    printf 'FAIL: stage 0 accepted invalid arguments\n' >&2
    exit 1
  fi
  grep -Fq -- "$error" "$temp/error"
}

bash "$TEST_DIR/../stage0.sh" --help | grep -q '<host> <github-user>'
fail_args 'Usage:' "$sha" "$sha"
fail_args 'Usage:' "$core_url" "$sha" "$realm_url" "$sha"
fail_args 'full 40-character commit SHAs' "$core_url" main "$realm_url" "$sha" "$host" "$username"
fail_args 'full 40-character commit SHAs' "$core_url" "$sha" "$realm_url" abc "$host" "$username"
fail_args 'different repositories' "$core_url" "$sha"   https://github.com/Fixture-Org/CORE.git "$sha" "$host" "$username"
fail_args 'invalid GitHub username' "$core_url" "$sha" "$realm_url" "$sha" "$host" 'user@example.invalid'
for invalid in '' ../other recovery.example.invalid '-recovery' 'recovery-'; do
  fail_args 'invalid host declaration name' "$core_url" "$sha" "$realm_url" "$sha" "$invalid" "$username"
done
for invalid in http://github.com/fixture-org/core.git https://github.com.evil.invalid/org/core.git   https://github.com:443/fixture-org/core.git https://user@github.com/org/core.git   https://github.com/org/core https://github.com/org/..git https://github.com/org/...git   'https://github.com/org/%2e%2e.git' 'https://github.com/org/core.git?x=1'   'https://github.com/org/core.git#fragment' https://github.com/org/core.git.git   $'https://github.com/org/core.git\npassword=fixture'; do
  fail_args 'invalid core URL' "$invalid" "$sha" "$realm_url" "$sha" "$host" "$username"
  fail_args 'invalid realm URL' "$core_url" "$sha" "$invalid" "$sha" "$host" "$username"
done
stage0_parse_args "$core_url" "$sha" "$realm_url" "$sha" "$host" "$username"
[[ "$STAGE0_CORE" == fixture-org/core.git && "$STAGE0_REALM" == fixture-org/realm.git ]]
[[ "$STAGE0_USER" == "$username" ]]

fixture="$temp/host-selection"
mkdir -p "$fixture/ops/hosts/$host" "$fixture/ops/hosts/other-node"
touch "$fixture/ops/hosts/$host/modules.conf" "$fixture/ops/hosts/other-node/modules.conf"
cat > "$fixture/ops/bootstrap.sh" <<'BOOTSTRAP'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 2 && "$1" == users && "$2" == --dry-run ]]
[[ "$HCE_REALM_DIR" == "${BASH_SOURCE[0]%/bootstrap.sh}" ]]
[[ "$HCE_CORE_DIR" == "${BASH_SOURCE[0]%/ops/bootstrap.sh}/hce" ]]
[[ -z "${STAGE0_TEST_ENV+x}" ]]
printf 'users dry-run: %s\n' "$HCE_HOST"
BOOTSTRAP

HCE_HOST=other-node HCE_REALM_DIR=/tmp/untrusted STAGE0_TEST_ENV=inherited   stage0_validate_users "$fixture" "$host" 2>"$temp/plan"
grep -Fxq "users dry-run: $host" "$temp/plan"
if (stage0_validate_users "$fixture" missing) >"$temp/error" 2>&1; then
  printf 'FAIL: stage 0 accepted an undeclared host\n' >&2
  exit 1
fi
grep -q 'host is not declared at the pinned realm revision: missing' "$temp/error"
printf 'PASS: repository, revision and host input validation and explicit users dry-run.\n'

source_repo="$temp/source"
stage0_git init --quiet --template='' "$source_repo"
printf 'first\n' >"$source_repo/version"
stage0_git -C "$source_repo" add -- version
stage0_git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid \
  commit --quiet -m first
first="$(stage0_git -C "$source_repo" rev-parse HEAD)"
printf 'second\n' >"$source_repo/version"
stage0_git -C "$source_repo" add -- version
stage0_git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid \
  commit --quiet -m second
second="$(stage0_git -C "$source_repo" rev-parse HEAD)"

# Override only the transport in this test so it can exercise real Git offline.
(
  stage0_auth_git() { stage0_git -c protocol.file.allow=always "$@"; }
  stage0_checkout "file://$source_repo" "$first" "$temp/checkout"
)
[[ "$(stage0_git -C "$temp/checkout" rev-parse HEAD)" == "$first" ]]
[[ "$(cat "$temp/checkout/version")" == first ]]
if stage0_git -C "$temp/checkout" symbolic-ref -q HEAD; then
  printf 'FAIL: checkout follows a branch\n' >&2
  exit 1
fi

if stage0_git ls-remote "file://$source_repo" >"$temp/transport-error" 2>&1; then
  printf 'FAIL: production Git transport allowed a local file URL\n' >&2
  exit 1
fi
grep -q "transport 'file' not allowed" "$temp/transport-error"

if (
  stage0_auth_git() { stage0_git -c protocol.file.allow=always "$@"; }
  stage0_checkout "file://$source_repo" "$sha" "$temp/missing-revision"
) >"$temp/revision-error" 2>&1; then
  printf 'FAIL: stage 0 accepted an unavailable pinned commit\n' >&2
  exit 1
fi
grep -q 'could not fetch the pinned commit' "$temp/revision-error"

if (
  # Simulate a fetch that returns success with a different FETCH_HEAD.
  stage0_auth_git() {
    stage0_git -c protocol.file.allow=always -C "$2" fetch --quiet origin "$second"
  }
  stage0_checkout "file://$source_repo" "$first" "$temp/wrong-revision"
) >"$temp/revision-error" 2>&1; then
  printf 'FAIL: stage 0 accepted a mismatched pinned commit\n' >&2
  exit 1
fi
grep -q 'fetched commit differs from the requested commit' "$temp/revision-error"

ln -s version "$source_repo/link"
stage0_git -C "$source_repo" add -- link
stage0_git -C "$source_repo" -c user.name=Fixture -c user.email=fixture@example.invalid \
  commit --quiet -m symlink
unsafe="$(stage0_git -C "$source_repo" rev-parse HEAD)"
if (
  stage0_auth_git() { stage0_git -c protocol.file.allow=always "$@"; }
  stage0_checkout "file://$source_repo" "$unsafe" "$temp/unsafe-tree"
) >"$temp/tree-error" 2>&1; then
  printf 'FAIL: stage 0 accepted a symlink in the pinned tree\n' >&2
  exit 1
fi
grep -q 'does not accept symlinks or submodules' "$temp/tree-error"
[[ ! -e "$temp/unsafe-tree/link" ]]

STAGE0_STORE="$temp/.git-credentials"
fixture_pat='github_pat_''bootstrap_fixture'
rotated_pat='github_pat_''rotation_fixture'
other_pat='github_pat_''unrelated_fixture'
expected_pat="$fixture_pat"
expected_store=
reject_realm=no
prompt_available=yes

# The lifecycle tests use real credential helpers with a fixture Git transport.
# The production ownership check runs below only when the test itself is root.
if [[ "$EUID" != 0 ]]; then
  stage0_check_store() { :; }
fi

stage0_read_pat() {
  [[ "$prompt_available" == yes ]] || return 1
  printf 'prompt\n' >> "$temp/prompts"
  printf '%s\n' "$expected_pat"
}

stage0_checkout() {
  local url="$1" sha="$2" known_pat
  if [[ -n "$expected_store" ]]; then
    cmp -s -- "$expected_store" "$STAGE0_STORE" || return 1
  else
    [[ ! -e "$STAGE0_STORE" ]] || return 1
  fi
  known_pat="$(stage0_credential_input "${url#https://github.com/}" |
    stage0_auth_git credential fill)" || return 1
  [[ "$known_pat" == *$'\n'"password=$expected_pat" ]] || return 1
  case "$url" in
    "https://github.com/$STAGE0_CORE") [[ "$sha" == "$first" ]] ;;
    "https://github.com/$STAGE0_REALM") [[ "$sha" == "$second" && "$reject_realm" == no ]] ;;
    *) return 1 ;;
  esac
}

run_fixture() (
  STAGE0_SOCKET="$(mktemp -d "$temp/cache.XXXXXX")/socket"
  trap stage0_clear_cache EXIT
  stage0_fetch_release "$first" "$second" "$temp/release"
)

prompt_available=no
if run_fixture >"$temp/unavailable-pat" 2>&1; then
  printf 'FAIL: stage 0 authenticated without an available credential\n' >&2
  exit 1
fi
[[ ! -e "$STAGE0_STORE" && ! -e "$temp/prompts" ]]
prompt_available=yes

reject_realm=yes
if run_fixture >"$temp/access-error" 2>&1; then
  printf 'FAIL: denied realm access unexpectedly succeeded\n' >&2
  exit 1
fi
[[ ! -e "$STAGE0_STORE" ]]

reject_realm=no
run_fixture >"$temp/first-run" 2>&1
if stat -c '%a:%i' "$STAGE0_STORE" >/dev/null 2>&1; then
  state="$(stat -c '%a:%i' "$STAGE0_STORE")"
  store_state() { stat -c '%a:%i' "$STAGE0_STORE"; }
else
  state="$(stat -f '%Lp:%i' "$STAGE0_STORE")"
  store_state() { stat -f '%Lp:%i' "$STAGE0_STORE"; }
fi
[[ "$state" == 600:* ]]
for repo in "$STAGE0_CORE" "$STAGE0_REALM"; do
  [[ "$(stage0_stored_pat "$repo")" == "$fixture_pat" ]]
done
if stage0_stored_pat "$fixture-org/another.git" >"$temp/unrelated"; then
  printf 'FAIL: a credential was returned for a different GitHub path\n' >&2
  exit 1
fi

# The previous private loader stored the same native credential URL format.
for repo in "$STAGE0_CORE" "$STAGE0_REALM"; do
  grep -Fxq "https://$username:$fixture_pat@github.com/$repo" "$STAGE0_STORE"
done
if (STAGE0_USER=another-user; stage0_stored_pat "$STAGE0_CORE") >"$temp/unrelated"; then
  printf 'FAIL: credential lookup crossed usernames\n' >&2
  exit 1
fi

cp -- "$STAGE0_STORE" "$temp/verified-store"
expected_store="$temp/verified-store"
run_fixture >"$temp/reused" 2>&1
[[ "$(wc -l < "$temp/prompts" | tr -d ' ')" == 2 ]]
[[ "$(store_state)" == "$state" ]]
cmp -- "$temp/verified-store" "$STAGE0_STORE"

reject_realm=yes
if run_fixture >"$temp/saved-access-error" 2>&1; then
  printf 'FAIL: saved credentials unexpectedly bypassed denied realm access\n' >&2
  exit 1
fi
[[ "$(store_state)" == "$state" ]]
cmp -- "$temp/verified-store" "$STAGE0_STORE"
[[ "$(wc -l < "$temp/prompts" | tr -d ' ')" == 2 ]]

stage0_credential_input "$fixture-org/unrelated.git" "$other_pat" | stage0_store_git credential approve
for repo in "$STAGE0_CORE" "$STAGE0_REALM"; do
  stage0_credential_input "$repo" | stage0_store_git credential reject
  if stage0_stored_pat "$repo" >"$temp/rejected"; then
    printf 'FAIL: rotation left a selected credential in place\n' >&2
    exit 1
  fi
done
[[ "$(stage0_stored_pat "$fixture-org/unrelated.git")" == "$other_pat" ]]
cp -- "$STAGE0_STORE" "$temp/unrelated-store"
expected_store="$temp/unrelated-store"
expected_pat="$rotated_pat"
reject_realm=no
run_fixture >"$temp/rotated" 2>&1
for repo in "$STAGE0_CORE" "$STAGE0_REALM"; do
  [[ "$(stage0_stored_pat "$repo")" == "$rotated_pat" ]]
done
[[ "$(stage0_stored_pat "$fixture-org/unrelated.git")" == "$other_pat" ]]
[[ "$(wc -l < "$temp/prompts" | tr -d ' ')" == 3 ]]
if compgen -G "$temp/cache.*" >/dev/null; then
  printf 'FAIL: temporary credential-cache directory was left behind\n' >&2
  exit 1
fi

if [[ "$EUID" == 0 ]]; then
  stage0_check_store
  chmod 0644 "$STAGE0_STORE"
  if (stage0_check_store) >"$temp/unsafe-mode" 2>&1; then
    printf 'FAIL: world-readable store accepted\n' >&2
    exit 1
  fi
  chmod 0600 "$STAGE0_STORE"
  ln -s "$STAGE0_STORE" "$temp/symlink"
  if (STAGE0_STORE="$temp/symlink"; stage0_check_store) >"$temp/unsafe-link" 2>&1; then
    printf 'FAIL: symlink store accepted\n' >&2
    exit 1
  fi
fi
if grep -Fq -e "$fixture_pat" -e "$rotated_pat" -e "$other_pat" \
    "$temp/checkout/.git/config" "$temp/unavailable-pat" "$temp/access-error" "$temp/first-run" "$temp/reused" "$temp/saved-access-error" "$temp/rotated"; then
  printf 'FAIL: a fixture credential was written to output or checkout configuration\n' >&2
  exit 1
fi
printf 'PASS: stage 0 pins full SHAs and writes credentials only after both fetches succeed.\n'
printf 'PASS: native store scopes, reuses and rotates credentials with mode 0600.\n'
