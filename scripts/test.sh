#!/usr/bin/env bash
# Runs the test suite. With only the Command Line Tools installed (no Xcode), the Swift Testing
# framework lives outside the default search path, so point the compiler and linker at it.
set -euo pipefail

# Test runs share the release app's data folder by default, so give them a throwaway one.
DSHIFT_DATA_DIR="$(mktemp -d)"
export DSHIFT_DATA_DIR
trap 'rm -rf "$DSHIFT_DATA_DIR"' EXIT

frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [[ -d "$frameworks/Testing.framework" ]]; then
  swift test -Xswiftc -F"$frameworks" -Xlinker -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks" "$@"
else
  swift test "$@"
fi
