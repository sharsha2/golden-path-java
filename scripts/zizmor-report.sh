#!/usr/bin/env bash
# Turn zizmor's SARIF output into a readable report for the job summary.
#
# Usage: scripts/zizmor-report.sh <zizmor.sarif>
#
# zizmor audits the workflow files themselves - the things attackers actually
# target: untrusted input reaching a shell, dangerous triggers, over-broad
# permissions, unpinned actions, cache poisoning.
set -euo pipefail
SARIF="${1:?path to zizmor sarif}"

TOTAL=$(jq '[.runs[].results[]?] | length' "$SARIF")

echo "# Workflow audit (zizmor)"
echo
if [ "$TOTAL" -eq 0 ]; then
  echo "**PASS** - no issues found in the workflow files."
else
  echo "**FAIL** - $TOTAL issue(s) found. Each one is a weakness in the pipeline itself, not in the app."
fi
echo

echo "## What was checked"
echo
echo "| File | Issues |"
echo "|---|---|"
# Every workflow file, each with its own count, so the table is never blank and
# a clean file is visibly clean rather than just absent.
for f in .github/workflows/*.yml .github/workflows/*.yaml .github/dependabot.yml; do
  [ -e "$f" ] || continue
  n=$(jq --arg f "$f" '[.runs[].results[]?
        | select(.locations[0].physicalLocation.artifactLocation.uri == $f)] | length' "$SARIF")
  echo "| \`$f\` | $n |"
done
echo

if [ "$TOTAL" -gt 0 ]; then
  echo "## Findings"
  echo
  echo "| Severity | Check | Where | Problem |"
  echo "|---|---|---|---|"
  jq -r '
    .runs[].results[]?
    | . as $r
    | "| \($r.level // "note") | `\($r.ruleId | sub("^zizmor/";""))` | `\($r.locations[0].physicalLocation.artifactLocation.uri):\($r.locations[0].physicalLocation.region.startLine // 0)` | \($r.message.text | gsub("\n";" ")) |"
  ' "$SARIF"
  echo
  echo "Fix these rather than suppressing them. The full text output is attached"
  echo "to this run as the **zizmor-<sha>** artifact."
else
  echo "The SARIF and plain-text output are attached to this run as the"
  echo "**zizmor-<sha>** artifact, under Artifacts at the bottom of the run page."
fi
