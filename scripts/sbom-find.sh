#!/usr/bin/env bash
# Look one library up across several SBOM files.
#
# Useful for comparing what different tools found in the same image, and for
# answering "are we affected?" when a new CVE lands.
#
# Usage: scripts/sbom-find.sh <library-name> <sbom files...>
set -euo pipefail
lib="$1"; shift
for f in "$@"; do
  jq -r --arg lib "$lib" --arg f "$f" \
    '.components[] | select(.name == $lib) | "\($f): \(.name) \(.version)"' "$f"
done
