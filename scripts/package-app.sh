#!/bin/zsh
set -euo pipefail

SCRIPT_DIR=${0:A:h}
PROJECT_DIR=${SCRIPT_DIR:h}
# release: Developer ID signed and notarized (needs credentials).
# local-release: optimized and stripped, signed locally (ad hoc), not notarized.
# debug: unoptimized development build with symbols.
CONFIGURATION=${1:-release}
case "${CONFIGURATION}" in
    release|local-release) BUILD_CONFIGURATION=release ;;
    debug) BUILD_CONFIGURATION=debug ;;
    *) echo "usage: $0 [release|local-release|debug]" >&2; exit 2 ;;
esac
# Debug archives go to their own folder so they never replace a release archive.
if [[ "${BUILD_CONFIGURATION}" == "debug" ]]; then
    OUTPUT_DIR=${UPKEEP_OUTPUT_DIR:-${PROJECT_DIR}/outputs/debug}
else
    OUTPUT_DIR=${UPKEEP_OUTPUT_DIR:-${PROJECT_DIR}/outputs}
fi
STAGING_DIR=$(mktemp -d)
BUILD_DIR=$(mktemp -d)
trap 'rm -rf "${STAGING_DIR}" "${BUILD_DIR}"' EXIT
APP_DIR=${STAGING_DIR}/Upkeep.app
ARCHIVE_PATH=${OUTPUT_DIR}/Upkeep.zip

cd "${PROJECT_DIR}"
SDK_NAME=${UPKEEP_SDK:-macosx}
SDK_PATH=$(xcrun --sdk "${SDK_NAME}" --show-sdk-path)
SDK_VERSION=$(xcrun --sdk "${SDK_NAME}" --show-sdk-version)
if (( ${SDK_VERSION%%.*} < 26 )); then
    echo "Upkeep requires the macOS 26 SDK or newer (Xcode 26.6+ recommended)." >&2
    exit 1
fi
LINKER_PLATFORM_FLAGS=(
    -Xlinker -platform_version
    -Xlinker macos
    -Xlinker 14.0
    -Xlinker "${SDK_VERSION}"
)
# Use the same architecture list for the build and the product lookup. SwiftPM
# puts universal products in a different directory from host-only products.
BUILD_FLAGS=(
    -c "${BUILD_CONFIGURATION}" --sdk "${SDK_PATH}" --scratch-path "${BUILD_DIR}"
    --arch arm64 --arch x86_64
)
swift build "${BUILD_FLAGS[@]}" --product Upkeep "${LINKER_PLATFORM_FLAGS[@]}"
BIN_DIR=$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)

mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_DIR}/Upkeep" "${APP_DIR}/Contents/MacOS/Upkeep"
cp "${PROJECT_DIR}/Support/Info.plist" "${APP_DIR}/Contents/Info.plist"
cp "${PROJECT_DIR}/Support/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"
cp "${PROJECT_DIR}/LICENSE" "${APP_DIR}/Contents/Resources/LICENSE"
cp "${PROJECT_DIR}/THIRD_PARTY_NOTICES.md" "${APP_DIR}/Contents/Resources/THIRD_PARTY_NOTICES.md"
if [[ -d "${BIN_DIR}/Upkeep_Upkeep.bundle" ]]; then
    RESOURCE_BUNDLE="${APP_DIR}/Contents/Resources/Upkeep_Upkeep.bundle"
    ditto "${BIN_DIR}/Upkeep_Upkeep.bundle" "${RESOURCE_BUNDLE}"
    # Resize only the staged copies. Finder retains the full-resolution ICNS.
    # The dynamic Dock art fits a 256pt Retina tile, manager logos at most 56pt.
    RESOURCES="${RESOURCE_BUNDLE}/Contents/Resources"
    [[ -d "${RESOURCES}" ]] || RESOURCES="${RESOURCE_BUNDLE}"
    # The light 512px artwork already ships inside AppIcon.icns. Keep the
    # SwiftPM fallback only in unpackaged builds.
    rm -f "${RESOURCES}/AppIcon.png"
    /usr/bin/sips -Z 512 "${RESOURCES}/AppIconDark.png" >/dev/null
    # Keep the small Python logo intact. Re-encoding it with sips
    # doubles its size. Recompress only the artwork that was resized.
    LOGOS=("${RESOURCES}"/{bun,cargo,composer,nix,rubygems,sparkle}.png)
    /usr/bin/sips -Z 128 "${LOGOS[@]}" >/dev/null
    mkdir "${STAGING_DIR}/compressed"
    xcrun pngcrush -q -d "${STAGING_DIR}/compressed" "${RESOURCES}/AppIconDark.png" "${LOGOS[@]}"
    mv "${STAGING_DIR}/compressed/"*.png "${RESOURCES}/"
else
    echo "Missing Upkeep resources in ${BIN_DIR}. Packaging stopped." >&2
    exit 1
fi
chmod +x "${APP_DIR}/Contents/MacOS/Upkeep"

if [[ "${BUILD_CONFIGURATION}" == "release" ]]; then
    # Preserve the previous build's symbols until the new app passes signing.
    dsymutil "${APP_DIR}/Contents/MacOS/Upkeep" -o "${STAGING_DIR}/Upkeep.app.dSYM"
    strip -x "${APP_DIR}/Contents/MacOS/Upkeep"
    ditto -c -k --keepParent "${STAGING_DIR}/Upkeep.app.dSYM" "${STAGING_DIR}/Upkeep.app.dSYM.zip"
fi

for arch in arm64 x86_64; do
    if ! xcrun lipo -verify_arch "${arch}" "${APP_DIR}/Contents/MacOS/Upkeep"; then
        echo "Missing ${arch} executable. Packaging stopped." >&2
        exit 1
    fi
done
xattr -cr "${APP_DIR}"
if [[ "${CONFIGURATION}" == "release" ]]; then
    : "${UPKEEP_SIGNING_IDENTITY:?Set UPKEEP_SIGNING_IDENTITY to a Developer ID Application certificate name.}"
    : "${UPKEEP_NOTARY_PROFILE:?Set UPKEEP_NOTARY_PROFILE to an xcrun notarytool keychain profile.}"
    # The hardened runtime blocks Apple events unless the app is entitled to
    # send them; Upkeep uses them to run password-protected Homebrew commands
    # in Terminal.
    codesign \
        --force \
        --options runtime \
        --timestamp \
        --entitlements "${PROJECT_DIR}/Support/Upkeep.entitlements" \
        --sign "${UPKEEP_SIGNING_IDENTITY}" \
        "${APP_DIR}"
else
    codesign --force --sign - "${APP_DIR}"
fi
codesign --verify --all-architectures --deep --strict "${APP_DIR}"

mkdir -p "${OUTPUT_DIR}"
STAGED_ARCHIVE=${STAGING_DIR}/Upkeep.zip
archive_app() {
    local level=6
    if [[ "${BUILD_CONFIGURATION}" == "release" ]]; then level=9; fi
    ditto -c -k --zlibCompressionLevel "${level}" --sequesterRsrc --keepParent "${APP_DIR}" "${STAGED_ARCHIVE}"
}
archive_app

if [[ "${CONFIGURATION}" == "release" ]]; then
    xcrun notarytool submit "${STAGED_ARCHIVE}" \
        --keychain-profile "${UPKEEP_NOTARY_PROFILE}" \
        --wait
    xcrun stapler staple "${APP_DIR}"
    xcrun stapler validate "${APP_DIR}"
    rm -f "${STAGED_ARCHIVE}"
    archive_app
    "${PROJECT_DIR}/scripts/validate-release.sh" "${APP_DIR}"
fi

mv -f "${STAGED_ARCHIVE}" "${ARCHIVE_PATH}"
if [[ "${BUILD_CONFIGURATION}" == "release" ]]; then
    mv -f "${STAGING_DIR}/Upkeep.app.dSYM.zip" "${OUTPUT_DIR}/Upkeep.app.dSYM.zip"
    (cd "${OUTPUT_DIR}" && shasum -a 256 Upkeep.zip > Upkeep.zip.sha256)
    # Installed copies of Upkeep only install updates signed with this key.
    UPDATE_KEY=${UPKEEP_UPDATE_SIGNING_KEY:-$HOME/.config/upkeep/update-signing.key}
    rm -f "${OUTPUT_DIR}/Upkeep.zip.sig"
    if [[ -f "${UPDATE_KEY}" ]]; then
        swift "${PROJECT_DIR}/scripts/update-signing.swift" sign "${ARCHIVE_PATH}" "${UPDATE_KEY}" > "${OUTPUT_DIR}/Upkeep.zip.sig"
        echo "Signed ${ARCHIVE_PATH} for in-app updates"
    else
        echo "warning: no update signing key at ${UPDATE_KEY}; Upkeep.zip.sig not created, so in-app updates cannot install this release" >&2
    fi
fi

echo "Packaged ${ARCHIVE_PATH}"
