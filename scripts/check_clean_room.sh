#!/usr/bin/env bash
# Guard against leaking internal reverse-engineering references or local paths
# into the public repository.
set -euo pipefail

cd "$(dirname "$0")/.."

PATTERN='0x100e|内部 REA|1002552|Ghidra|/Users/[A-Za-z0-9._-]+|26\.1214'
MATCHES=$(grep -RInE "$PATTERN" . \
  --exclude-dir=.git \
  --exclude-dir=.build \
  --exclude-dir=build \
  --exclude-dir=bin \
  --exclude-dir=obj \
  --exclude-dir=TestResults \
  --exclude-dir=DerivedData \
  --exclude-dir=项目认知 \
  --exclude='check_clean_room.sh' 2>/dev/null || true)

if [ -n "$MATCHES" ]; then
  echo "Clean-room guard failed: forbidden internal references found:" >&2
  echo "$MATCHES" >&2
  exit 1
fi

echo "Clean-room guard passed."
