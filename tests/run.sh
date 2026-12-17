#!/usr/bin/env bash
set -euo pipefail

test_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
bash -n "$test_dir/../stage0.sh"
bash "$test_dir/test-stage0.sh"
bash "$test_dir/test-handoff.sh"
