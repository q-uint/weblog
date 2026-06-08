#!/usr/bin/env bash
# Build the site and mirror it to the server. rsync --delete makes the remote
# an exact copy of zig-out/, removing any stale files from deleted pages.
set -euo pipefail

cd "$(dirname "$0")"

REMOTE="${REMOTE:-0x51:/var/www/weblog.0x51.dev/html/}"

nix develop --command zig build install

# Trailing slash on zig-out/ copies its contents, not the directory itself.
rsync -az --delete --human-readable zig-out/ "$REMOTE"
