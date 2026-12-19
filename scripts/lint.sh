#!/usr/bin/env bash
set -euo pipefail

# Veyo Mobile fast static lint (0-token, <1s)
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

fail() {
    echo "LINT ERROR: $1" >&2
    exit 1
}

# 1. Info.plist syntax & required keys
plutil -lint App/VeyoMobileApp/Info.plist >/dev/null || fail "App/VeyoMobileApp/Info.plist is invalid."
for key in CFBundleShortVersionString CFBundleVersion NSPhotoLibraryUsageDescription; do
    grep -q "$key" App/VeyoMobileApp/Info.plist || fail "Info.plist is missing required key: $key"
done

# 2. Pure engine/core packages must stay decoupled from AppKit / CLibRaw
if grep -rnE '^\s*import\s+(AppKit|CLibRaw)\b' Packages/VeyoMobileCore/Sources Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >/dev/null 2>&1; then
    grep -rnE '^\s*import\s+(AppKit|CLibRaw)\b' Packages/VeyoMobileCore/Sources Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >&2
    fail "Mobile packages must not import AppKit or CLibRaw."
fi

# 3. Video & Photo engines must remain UI-framework free (no SwiftUI)
if grep -rnE '^\s*import\s+SwiftUI\b' Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >/dev/null 2>&1; then
    grep -rnE '^\s*import\s+SwiftUI\b' Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >&2
    fail "VeyoVideoEngine and VeyoPhotoEngine must not import SwiftUI."
fi

# 4. No force-try (try!) or forced casts (as!) in Video & Photo engine layers
if grep -rnE '\btry!|\bas!' Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >/dev/null 2>&1; then
    grep -rnE '\btry!|\bas!' Packages/VeyoVideoEngine/Sources Packages/VeyoPhotoEngine/Sources >&2
    fail "VeyoVideoEngine and VeyoPhotoEngine must not use force-try (try!) or forced casts (as!)."
fi

echo "lint.sh: all Veyo Mobile architectural and safety checks passed."
