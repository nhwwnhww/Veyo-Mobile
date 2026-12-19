#!/usr/bin/env bash
set -euo pipefail

# Veyo Mobile low-token check script:
# NEVER launches any Simulator or installs to device.
# Default mode runs `xcodebuild` targeting generic/platform=iOS (compile-only, no signing),
# writes full output to /tmp/veyo-mobile-check.log, and prints ONLY <= 25 unique error lines.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

LOG_FILE="/tmp/veyo-mobile-check.log"
MAX_LINES=25
PARSE_ONLY=false
SHOW_WARNINGS=false

for arg in "$@"; do
    case "$arg" in
        --parse-only) PARSE_ONLY=true ;;
        --warnings) SHOW_WARNINGS=true ;;
        -h|--help)
            cat <<'EOF'
Usage: ./scripts/check.sh [--parse-only] [--warnings]
  --parse-only  Fast syntax-only check via `xcrun swiftc -parse` (no xcodebuild)
  --warnings    Include compiler warnings in truncated output
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 2
            ;;
    esac
done

: > "${LOG_FILE}"

# 0. Architectural & safety lint (0-token fast fail)
if [[ -x "./scripts/lint.sh" ]]; then
    if ! ./scripts/lint.sh >> "${LOG_FILE}" 2>&1; then
        echo "FAIL [lint]:"
        tail -n "${MAX_LINES}" "${LOG_FILE}"
        echo "Full log: ${LOG_FILE}"
        exit 1
    fi
fi

# 1. Fast syntax parse grouped by module (avoids duplicate-filename collisions across packages)
if [[ "${PARSE_ONLY}" == "true" ]]; then
    TOTAL_FILES=0
    MODULES=(App Packages/*/Sources)
    for mod in "${MODULES[@]}"; do
        [[ -d "${mod}" ]] || continue
        SWIFT_FILES=()
        while IFS= read -r f; do
            [[ -n "$f" ]] && SWIFT_FILES+=("$f")
        done < <(find "${mod}" -name '*.swift' ! -name 'Package.swift' -type f | sort)

        [[ ${#SWIFT_FILES[@]} -eq 0 ]] && continue
        TOTAL_FILES=$((TOTAL_FILES + ${#SWIFT_FILES[@]}))

        if ! xcrun swiftc -parse "${SWIFT_FILES[@]}" >> "${LOG_FILE}" 2>&1; then
            echo "FAIL [swiftc -parse in ${mod}] (showing up to ${MAX_LINES} lines):"
            grep -E "error:" "${LOG_FILE}" | head -n "${MAX_LINES}" || tail -n "${MAX_LINES}" "${LOG_FILE}"
            echo "Full log: ${LOG_FILE}"
            exit 1
        fi
    done
    echo "PASS: swiftc -parse (${TOTAL_FILES} files across modules, 0 syntax errors)"
    exit 0
fi

# 2. Full iOS compile check (generic/platform=iOS, NO Simulator, NO device install, NO signing)
if ! xcodebuild \
    -project VeyoMobile.xcodeproj \
    -scheme VeyoMobile \
    -configuration Debug \
    -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO \
    build >> "${LOG_FILE}" 2>&1; then
    echo "FAIL [xcodebuild iOS] (showing up to ${MAX_LINES} unique error lines):"
    if grep -E "error:|fatal error:" "${LOG_FILE}" >/dev/null 2>&1; then
        grep -E "error:|fatal error:" "${LOG_FILE}" | awk '!seen[$0]++' | head -n "${MAX_LINES}"
    else
        tail -n "${MAX_LINES}" "${LOG_FILE}"
    fi
    echo "Full log: ${LOG_FILE}"
    exit 1
fi

if [[ "${SHOW_WARNINGS}" == "true" ]]; then
    WARN_COUNT="$(grep -c "warning:" "${LOG_FILE}" || true)"
    if [[ "${WARN_COUNT}" -gt 0 ]]; then
        echo "WARNINGS (${WARN_COUNT} total, showing up to ${MAX_LINES}):"
        grep "warning:" "${LOG_FILE}" | awk '!seen[$0]++' | head -n "${MAX_LINES}"
    fi
fi

echo "PASS: VeyoMobile generic/platform=iOS build (0 errors, no Simulator used)"

DIFF_STAT="$(git diff --stat 2>/dev/null || true)"
if [[ -n "${DIFF_STAT}" ]]; then
    echo "--- git diff --stat ---"
    echo "${DIFF_STAT}"
fi
