#!/bin/bash
# Fails on any number in view code outside Shoebox/Core/Design (the Metrics files).
#
#   scripts/check-literals.sh                  # the whole app: Shoebox/Features and Shoebox/App
#   scripts/check-literals.sh Shoebox/Features/Viewer   # one area
#
# Allowed without comment: 0, 1, 2 and 0.5 (counting, halving, centring, unit fractions).
# Anything else belongs in a Metrics file (see Shoebox/Core/Design/Metrics.swift), or is
# replaced by a system default, a derived value or @ScaledMetric.
# A line that truly needs a number can end in `// literal-ok: <why>`; reviewers grep for those.
set -euo pipefail
cd "$(dirname "$0")/.."

# Files whose numbers are algorithms, data formats or debug tooling, not layout.
EXCLUDED=(
  Shoebox/Features/Editor/EditRenderer.swift        # Core Image coefficients for the adjustments and filters
  Shoebox/Features/Editor/EditRecipe.swift          # the saved edit format: ratios, unit-space crop math, versions
  Shoebox/Features/Editor/EditHistory.swift         # undo depth
  Shoebox/Features/Editor/VideoEditRendering.swift  # encoders need even pixel sizes
  Shoebox/Features/Editor/EditorDebugLaunch.swift   # DEBUG-only launch hooks
  Shoebox/Features/Viewer/ViewerDebugHooks.swift    # DEBUG-only key codes and synthetic events
  Shoebox/Features/Viewer/ViewerFormat.swift        # text formatting: units, video resolutions
  Shoebox/Features/Library/Grid/GridModel.swift     # data sectioning and search, no layout
)

paths=("$@")
[ ${#paths[@]} -eq 0 ] && paths=(Shoebox/Features Shoebox/App)

files=$(find "${paths[@]}" -name '*.swift' | sort)
for x in "${EXCLUDED[@]}"; do files=$(printf '%s\n' "$files" | grep -vxF "$x" || true); done
[ -z "$files" ] && { echo "check-literals: no files"; exit 0; }

# shellcheck disable=SC2086
printf '%s\n' "$files" | xargs awk '
  /\/\/ literal-ok: [^ ]/ { next }
  {
    s = $0
    gsub(/"([^"\\]|\\.)*"/, "\"\"", s)           # string contents (localized text)
    sub(/\/\/.*/, "", s)                          # comments
    bad = 0
    if (s ~ /0x[0-9A-Fa-f]/) bad = 1             # hex colours and the like
    gsub(/[A-Za-z_][A-Za-z_0-9]*/, "x", s)        # identifiers that contain digits
    while (!bad && match(s, /[0-9][0-9_]*(\.[0-9]+)?(e-?[0-9]+)?/)) {
      n = substr(s, RSTART, RLENGTH)
      if (n != "0" && n != "1" && n != "2" && n != "0.0" && n != "1.0" && n != "2.0" && n != "0.5") bad = 1
      s = substr(s, RSTART + RLENGTH)
    }
    if (bad) { line = $0; sub(/^[ \t]+/, "", line); print FILENAME ":" FNR ": " line; count++ }
  }
  END { if (count) { print "\n" count " hard-coded value(s). Move them to Metrics, or use a default, a derived value or @ScaledMetric." > "/dev/stderr"; exit 1 } }
'
echo "check-literals: clean"
