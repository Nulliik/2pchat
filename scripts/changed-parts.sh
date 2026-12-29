#!/usr/bin/env bash
# Tells the workflows which jobs a change needs, as lines for $GITHUB_OUTPUT:
#   code=     something other than documentation and the site changed
#   windows=  the Windows build may have changed
# Usage: scripts/changed-parts.sh <base commit>
# Without a base that can be compared with, everything is needed.
set -euo pipefail

base="${1:-}"
if [ -z "$base" ] || ! files="$(git diff --name-only --no-renames "$base" HEAD 2>/dev/null)"; then
  echo "code=true"
  echo "windows=true"
  exit 0
fi

code=false
windows=false
while IFS= read -r file; do
  case "$file" in
    '' | docs/* | site/* | *.md | .github/workflows/pages.yml) ;;
    *) code=true ;;
  esac
  case "$file" in
    clients/flutter/windows/*_test.go | *.md) ;;
    clients/flutter/windows/* | clients/flutter/pubspec.*) windows=true ;;
    clients/flutter/lib/profile/profile_database.dart | clients/flutter/lib/profile/sqlcipher_worker.dart | clients/flutter/integration_test/sqlcipher_test.dart) windows=true ;;
    clients/flutter/tool/build_tinyasr.py | clients/flutter/tool/tinyasr.sha256 | 2pchatGO/*/speech_models.json) windows=true ;;
    clients/flutter/lib/media/voice*.dart | clients/flutter/integration_test/voice_transcription_test.dart | clients/flutter/integration_test/sample_*.dart) windows=true ;;
    2pchatGO/*_windows.go | 2pchatGO/*/go.mod | 2pchatGO/*/go.sum) windows=true ;;
    2pchatGO/*/cmd/2pchat-flutter/* | 2pchatGO/*/cmd/2pchat-update/*) windows=true ;;
    .github/workflows/flutter-verify.yml | scripts/changed-parts.sh) windows=true ;;
  esac
done <<< "$files"
echo "code=$code"
echo "windows=$windows"
