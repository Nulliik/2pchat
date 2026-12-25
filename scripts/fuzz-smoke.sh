#!/usr/bin/env bash
# Fuzzes a few of the fuzz tests of a Go module for a short time each. Runs with
# consecutive numbers take turns, so all of them get their share.
# Usage, from the module: fuzz-smoke.sh <run number> [how many] [time for each]
set -euo pipefail

run="${1:?run number}"
count="${2:-4}"
time="${3:-15s}"

mapfile -t targets < <(grep -rEo --include='*_test.go' '^func Fuzz[A-Za-z0-9_]+' . |
  sed -E 's|^(.*)/[^/]+:func (.*)$|\1 \2|' | LC_ALL=C sort)
total="${#targets[@]}"
[ "$total" -gt 0 ] || { echo "no fuzz tests found" >&2; exit 1; }

for ((i = 0; i < count && i < total; i++)); do
  read -r package name <<< "${targets[$(((run * count + i) % total))]}"
  echo "== $package $name"
  # By default an interesting input is minimized for up to a minute, which is all
  # the time there is.
  go test "$package" -run '^$' -fuzz "^$name\$" -fuzztime "$time" -fuzzminimizetime 10x -parallel 2
done
