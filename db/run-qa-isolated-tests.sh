#!/usr/bin/env bash
# Run only inside the dedicated QA runner attached to the private Docker
# network. Never fall back to a host-published port or another database.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if [ "$#" -ne 0 ]; then
    echo "This QA entrypoint accepts no arguments." >&2
    exit 2
fi

if [ ! -f /.dockerenv ]; then
    echo "Run this entrypoint only inside the isolated QA runner container." >&2
    exit 2
fi

mkdir -p /tmp/opencode
export TMPDIR=/tmp/opencode
export PATH="/usr/sbin:/sbin:$PATH"

# Build with the project-pinned Connector/C++ 8.4 mounted by the runner. The
# source tree is read-only; only its external output mount is writable.
if ! bash build.sh; then
    echo "The application build failed in the isolated QA runner." >&2
    exit 1
fi

DB_NAME=BALBU_TECH_TEST DB_HOST=db DB_PORT=3306 \
    bash db/run-all-tests.sh --no-build
