#!/usr/bin/env bash
# Run a cosign verify command, retrying while the registry catches up.
#
# Usage: scripts/cosign-retry.sh <cosign args...>
#
# Why this exists: a registry's OCI referrers listing is eventually consistent.
# `cosign sign` / `cosign attest` can report success while the new referrer is
# not yet listed, so a verify running a second later sees only the artifacts
# written earlier and fails with "none of the attestations matched" or
# "no signatures found". The signature or attestation is present; the listing
# simply lagged.
#
# Retrying is correct here. We are not papering over a failed signature — we
# already know the write succeeded, because the signing step exited 0. What we
# must not do is turn a lagging read into a red build on a correct artifact.
#
# A genuinely missing or mismatched signature still fails, after the retries.
set -uo pipefail

ATTEMPTS="${COSIGN_RETRY_ATTEMPTS:-5}"

for i in $(seq 1 "$ATTEMPTS"); do
  if out=$(cosign "$@" 2>&1); then
    [ "$i" -gt 1 ] && echo "verified on attempt $i"
    exit 0
  fi
  if [ "$i" -lt "$ATTEMPTS" ]; then
    delay=$((i * 5))
    echo "not visible yet (attempt $i/$ATTEMPTS), retrying in ${delay}s"
    sleep "$delay"
  fi
done

echo "::error::cosign $1 failed after $ATTEMPTS attempts"
echo "$out"
exit 1
