#!/usr/bin/env bash
set -euo pipefail

test_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
temp="$(mktemp -d /tmp/stage0-handoff.XXXXXX)"
trap 'rm -rf -- "$temp"' EXIT
mkdir "$temp/bin"

# Exercise the exact operator command from the README with an offline download.
awk '
  /^<!-- recovery-command -->$/ { recipe=1; next }
  recipe && /^\x60\x60\x60bash$/ { code=1; next }
  code && /^\x60\x60\x60$/ { exit }
  code { print }
' "$test_dir/../README.md" > "$temp/recovery.sh"
[[ -s "$temp/recovery.sh" ]]

cat > "$temp/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 10 ]]
[[ "$1" == --disable && "$2" == --proto && "$3" == '=https' && "$4" == --tlsv1.2 ]]
[[ "$5" == --fail && "$6" == --silent && "$7" == --show-error && "$8" == --output ]]
[[ "${10}" == "https://raw.githubusercontent.com/$LOADER_OWNER/yellowlemon-bootstrap/$LOADER_COMMIT/stage0.sh" ]]
cp -- "$FIXTURE" "$9"
CURL
chmod 0755 "$temp/bin/curl"

if ! command -v sha256sum >/dev/null; then
  cat > "$temp/bin/sha256sum" <<'SHASUM'
#!/usr/bin/env bash
exec shasum -a 256 "$@"
SHASUM
  chmod 0755 "$temp/bin/sha256sum"
fi

cat > "$temp/stage0.fixture" <<'FIXTURE'
#!/usr/bin/env bash
set -euo pipefail
[[ "$#" == 6 && "$1" == "$CORE_URL" && "$2" == "$CORE_COMMIT" ]]
[[ "$3" == "$REALM_URL" && "$4" == "$REALM_COMMIT" && "$5" == "$HCE_HOST" && "$6" == "$GITHUB_USER" ]]
touch "$MARKER"
printf '/opt/yellowlemon-bootstrap/recovery-node.fixture\n'
FIXTURE

export PATH="$temp/bin:$PATH"
export LOADER_OWNER=fixture-project LOADER_COMMIT=1111111111111111111111111111111111111111
export CORE_URL=https://github.com/fixture-org/core.git
export REALM_URL=https://github.com/fixture-org/realm.git
export CORE_COMMIT=2222222222222222222222222222222222222222
export REALM_COMMIT=3333333333333333333333333333333333333333
export HCE_HOST=recovery-node GITHUB_USER=fixture-operator
export FIXTURE="$temp/stage0.fixture" MARKER="$temp/executed"

good_digest="$(sha256sum "$FIXTURE" | awk '{print $1}')"
if LOADER_SHA256=0000000000000000000000000000000000000000000000000000000000000000 \
    bash "$temp/recovery.sh" >"$temp/unexpected" 2>"$temp/check-error"; then
  printf 'FAIL: recovery command accepted an incorrect checksum\n' >&2
  exit 1
fi
[[ ! -e "$MARKER" && ! -s "$temp/unexpected" ]]
grep -q 'FAILED' "$temp/check-error"

if LOADER_COMMIT=main LOADER_SHA256="$good_digest" bash "$temp/recovery.sh"; then
  printf 'FAIL: recovery command accepted a mutable loader reference\n' >&2
  exit 1
fi
[[ ! -e "$MARKER" ]]

release="$(LOADER_SHA256="$good_digest" bash "$temp/recovery.sh" 2>"$temp/check")"
[[ -e "$MARKER" && "$release" == /opt/yellowlemon-bootstrap/recovery-node.fixture ]]
printf 'PASS: recovery download requires an immutable commit and a matching independent SHA-256.\n'
