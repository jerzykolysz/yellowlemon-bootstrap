# Yellowlemon Bootstrap

Stage 0 prepares a pinned HCE Core and realm checkout on Debian and runs
the selected host's initial `users --dry-run`. The realm's existing
`bootstrap.sh` delegates that plan to HCE. Stage 0 reports the release
directory on standard output after the plan succeeds.

## Recovery handoff

Keep the following values together in a trusted, independently distributed
recovery kit. Review the pinned loader, Core and realm revisions before
using them. Keep credentials outside the kit record.

| Value | Meaning |
| --- | --- |
| `LOADER_OWNER` | Owner of the public loader repository |
| `LOADER_COMMIT` | Full 40-character commit SHA of the reviewed public loader |
| `LOADER_SHA256` | SHA-256 of `stage0.sh` from the independent handoff |
| `CORE_URL`, `CORE_COMMIT` | Intended private HCE Core repository and its full commit SHA |
| `REALM_URL`, `REALM_COMMIT` | Intended private realm repository and its full commit SHA |
| `HCE_HOST` | Short host declaration present in the pinned realm |
| `GITHUB_USER` | GitHub account that owns the read-only credential |

Use canonical `https://github.com/owner/repository.git` URLs. The loader
accepts GitHub.com and treats the credential username independently of
the repository owner. A new enrollment uses one fine-grained PAT for
both repositories under its configured GitHub resource owner. Grant it
read-only Contents access to just the specified Core and realm.

## Download and verify

As root on the intended Debian host, confirm its identity using your
provider console or trusted SSH host key. Install `curl` and
`ca-certificates` from Debian if needed. Install the host prerequisites
for the initial users validator, including `sudo` (which provides
`visudo`) and `ssh-keygen` (provided by `openssh-client` on Debian).
Stage 0 installs Git and CA certificates if needed.

Set the variables above from your independently verified handoff. Run the
following block in Bash. It downloads the public file at the full commit
SHA without Git credentials, checks its SHA-256 and runs the verified file.

<!-- recovery-command -->
```bash
(
  set -euo pipefail
  [[ "$LOADER_OWNER" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}$ ]] || exit 1
  [[ "$LOADER_COMMIT" =~ ^[0-9a-f]{40}$ ]] || exit 1
  [[ "$LOADER_SHA256" =~ ^[0-9a-f]{64}$ ]] || exit 1
  umask 077
  download="$(mktemp -d)" || exit 1
  trap 'rm -rf -- "$download"' EXIT
  loader="$download/stage0.sh"
  curl --disable --proto '=https' --tlsv1.2 --fail --silent --show-error \
    --output "$loader" \
    "https://raw.githubusercontent.com/$LOADER_OWNER/yellowlemon-bootstrap/$LOADER_COMMIT/stage0.sh" || exit 1
  printf '%s  %s\n' "$LOADER_SHA256" "$loader" | sha256sum --check - >&2 || exit 1
  bash "$loader" "$CORE_URL" "$CORE_COMMIT" "$REALM_URL" "$REALM_COMMIT" \
    "$HCE_HOST" "$GITHUB_USER"
)
```

A successful run prints a directory under `/opt/yellowlemon-bootstrap`
with `hce` and `ops` checkouts. Package prerequisites, release staging
and credential enrollment can make local changes. The HCE call is a dry-run.
Review its result and use the realm's operator procedure for any apply.

## Credentials and local state

The first enrollment reads the PAT from the terminal with echo disabled.
Git operations use a temporary credential cache with HTTPS redirects
disabled. A successful fetch and exact checkout of both pinned revisions
allows enrollment in Git's native credential store at
`/root/.git-credentials`. It is plaintext and must be a regular,
non-linked `root:root` file with mode `0600`. Entries are matched by the
repository path and GitHub username. Keep the same URL casing and
username when reusing an existing entry. A failed fetch leaves the
persistent store untouched. Failed checkouts and plans discard their
staged release.

To rotate or clear access, use `git credential reject` for each selected
path as root, then rerun the verified loader to enroll again. Revoke the
old PAT on GitHub after rotation. The following clears just the two
selected repository entries for that username.

```bash
(
  set -euo pipefail
  cd /
  for url in "$CORE_URL" "$REALM_URL"; do
    printf 'protocol=https\nhost=github.com\npath=%s\nusername=%s\n\n' \
      "${url#https://github.com/}" "$GITHUB_USER" |
      env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C \
        GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null git \
        -c credential.useHttpPath=true -c credential.helper= \
        -c 'credential.helper=store --file=/root/.git-credentials' credential reject
  done
)
```

## Upgrade from a private loader

Existing recovery kits can continue to use their previously reviewed
private loader and pinned commits. In the new kit, record the public
loader commit and checksum, then provide both private URLs, both
revisions, the host and the GitHub username explicitly. The checkout
layout and native credential store are compatible with the earlier
workflow. Test the new path before retiring a working kit. Maintain the
generic loader here and keep private recovery instructions in the realm.

## Tests

Run `bash tests/run.sh` with Bash, Git and either `sha256sum` or `shasum`. The tests use temporary repositories,
an isolated native Git credential cache and synthetic credentials. They
run without a VPS, GitHub access or the real root credential store.
