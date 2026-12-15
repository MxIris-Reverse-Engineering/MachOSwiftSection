#!/bin/bash

set -e  # Exit on any error

# Builds an arm64 `swift-section` into Products/ and signs it ad hoc.
#
#     ./build-executable-product.sh [--swift-build]
#
# The build goes through MachOSwiftSection-Distribution.xcworkspace with
# xcodebuild. The workspace holds this package and
# PrecompiledLibraries/swift-syntax, a local package of prebuilt swift-syntax
# frameworks that stands in for the swift-syntax the macro packages depend on,
# so the build does not compile swift-syntax from source — the slowest part of a
# clean build. Every other dependency resolves to its remote version, as
# Package.swift declares it: the sibling checkouts MachOSwiftSection.xcworkspace
# references take no part.
#
# --swift-build, or a machine whose selected developer directory is the Command
# Line Tools rather than Xcode, builds with SwiftPM instead, compiling
# swift-syntax from source.
#
# Only arm64 is built. The build directories default to .build/ in this package
# and move with BUILD_DIRECTORY.
PRODUCT_NAME="swift-section"
WORKSPACE_NAME="MachOSwiftSection-Distribution.xcworkspace"
PACKAGE_DIRECTORY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIRECTORY="${BUILD_DIRECTORY:-${PACKAGE_DIRECTORY}/.build}"
PRODUCT_PATH="${PACKAGE_DIRECTORY}/Products/${PRODUCT_NAME}"

BUILDS_WITH_SWIFTPM=false
for ARGUMENT in "$@"; do
    case "${ARGUMENT}" in
        --swift-build) BUILDS_WITH_SWIFTPM=true ;;
        *)
            echo "Usage: $0 [--swift-build]"
            exit 64
            ;;
    esac
done

# A shell under Rosetta reports x86_64 too, and would build an x86_64 binary.
if [ "$(uname -m)" != "arm64" ]; then
    echo "Error: only arm64 is built, and this shell runs as $(uname -m)"
    exit 1
fi

# With this variable set the manifest builds from the sibling checkouts; a
# product meant for installation builds from the versions Package.swift declares.
unset USING_LOCAL_DEPENDENCIES

cd "${PACKAGE_DIRECTORY}"

if [ "${BUILDS_WITH_SWIFTPM}" = false ] && ! xcodebuild -version > /dev/null 2>&1; then
    echo "xcodebuild cannot run here (the Command Line Tools are selected); building with SwiftPM instead."
    BUILDS_WITH_SWIFTPM=true
fi

if [ "${BUILDS_WITH_SWIFTPM}" = false ]; then
    DERIVED_DATA_PATH="${BUILD_DIRECTORY}/DistributionDerivedData"
    # Resolved afresh on every build, as `swift package update` does for the
    # SwiftPM build: the lock file is not in git, and a kept one would hold every
    # dependency at the version an earlier build resolved.
    rm -f "${WORKSPACE_NAME}/xcshareddata/swiftpm/Package.resolved"
    echo "Building ${PRODUCT_NAME} (arm64) through ${WORKSPACE_NAME}..."
    # -skipMacroValidation: xcodebuild otherwise stops at the first package macro
    # nobody has trusted in Xcode on this machine.
    if ! xcodebuild build \
        -quiet \
        -workspace "${WORKSPACE_NAME}" \
        -scheme "${PRODUCT_NAME}" \
        -configuration Release \
        -destination "platform=macOS,arch=arm64" \
        -derivedDataPath "${DERIVED_DATA_PATH}" \
        -skipMacroValidation \
        -skipPackagePluginValidation \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES; then
        echo "Error: the workspace build failed. '$0 --swift-build' builds with SwiftPM instead."
        exit 1
    fi
    BUILT_PRODUCT_PATH="${DERIVED_DATA_PATH}/Build/Products/Release/${PRODUCT_NAME}"
else
    SCRATCH_PATH="${BUILD_DIRECTORY}/distribution"
    swift package --scratch-path "${SCRATCH_PATH}" update
    echo "Building ${PRODUCT_NAME} (arm64) with SwiftPM..."
    swift build -c release --product "${PRODUCT_NAME}" --scratch-path "${SCRATCH_PATH}"
    # Asked rather than assumed: Swift 6.4.2 moved the products out of
    # <scratch>/<triple>/release/.
    BUILT_PRODUCT_PATH="$(swift build -c release --product "${PRODUCT_NAME}" --scratch-path "${SCRATCH_PATH}" --show-bin-path)/${PRODUCT_NAME}"
fi

if [ ! -f "${BUILT_PRODUCT_PATH}" ]; then
    echo "Error: ${PRODUCT_NAME} not found at ${BUILT_PRODUCT_PATH}"
    exit 1
fi

# A new file rather than one overwritten in place: a signed binary overwritten in
# place gets killed on launch.
mkdir -p Products
rm -f "${PRODUCT_PATH}"
cp "${BUILT_PRODUCT_PATH}" "${PRODUCT_PATH}"

ARCHITECTURES="$(lipo -archs "${PRODUCT_PATH}")"
if [ "${ARCHITECTURES}" != "arm64" ]; then
    echo "Error: ${PRODUCT_PATH} holds '${ARCHITECTURES}', not arm64 alone"
    exit 1
fi

codesign --force --sign - "${PRODUCT_PATH}"

echo "Built ${PRODUCT_PATH} (arm64)."
