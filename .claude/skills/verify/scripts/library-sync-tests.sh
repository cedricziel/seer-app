#!/bin/sh
# Jellyfin client, offline sync and library view model tests in a disposable
# macOS package. SwiftData stores are in memory, credentials are fixtures and
# all requests hit URLProtocol fixtures.
set -eu

repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
verify_dir=$(mktemp -d "${TMPDIR:-/tmp}/seer-library-sync-tests.XXXXXX")
trap 'rm -rf "$verify_dir"' EXIT HUP INT TERM

core="$repo_root/Packages/SeerCore/Sources/SeerCore"
mkdir -p "$verify_dir/Sources/SeerCore" "$verify_dir/Sources/SeerApp" \
    "$verify_dir/Tests/LibraryViewModelTests"
cp "$core"/Models/*.swift "$core/Services/AuthSessionEvent.swift" \
    "$repo_root/.claude/skills/verify/fixtures/LibraryDependencies.swift" \
    "$verify_dir/Sources/SeerCore/"
cp "$repo_root/Features/Library/LibraryViewModel.swift" \
    "$repo_root/Features/Library/SeriesDetailViewModel.swift" "$verify_dir/Sources/SeerApp/"
{
    echo "import JellyfinClient"
    sed -n '/^enum LibraryGridDestination/,/^}/p' "$repo_root/Features/Library/LibraryGridView.swift"
} > "$verify_dir/Sources/SeerApp/LibraryGridDestination.swift"
cp "$repo_root/Tests/LibraryFeatureTests/LibraryLoadingTests.swift" \
    "$repo_root/Tests/LibraryFeatureTests/SeriesLoadingTests.swift" \
    "$verify_dir/Tests/LibraryViewModelTests/"
cp -R "$repo_root/Packages/JellyfinClient/Sources/JellyfinClient" \
    "$repo_root/Packages/OfflineSync/Sources/OfflineSync" "$verify_dir/Sources/"
cp -R "$repo_root/Tests/JellyfinClientTests" "$repo_root/Tests/OfflineSyncTests" "$verify_dir/Tests/"

cat > "$verify_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription

let jellyfin: [Target.Dependency] = [
    .product(name: "JellyfinAPI", package: "jellyfin-sdk-swift"),
    .product(name: "Get", package: "Get")
]
let package = Package(
    name: "LibrarySyncVerification",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/jellyfin/jellyfin-sdk-swift", exact: "3.3.0"),
        .package(url: "https://github.com/kean/Get", from: "2.2.1"),
        .package(url: "https://github.com/onevcat/Kingfisher", from: "8.0.0")
    ],
    targets: [
        .target(name: "SeerCore"),
        .target(name: "JellyfinClient", dependencies: ["SeerCore"] + jellyfin),
        .target(name: "OfflineSync", dependencies: ["SeerCore", "JellyfinClient", "Kingfisher"]),
        .testTarget(name: "JellyfinClientTests", dependencies: ["JellyfinClient", "SeerCore"]),
        .testTarget(name: "OfflineSyncTests", dependencies: ["OfflineSync", "JellyfinClient", "SeerCore"]),
        .target(name: "SeerApp", dependencies: ["SeerCore", "JellyfinClient", "OfflineSync"]),
        .testTarget(
            name: "LibraryViewModelTests",
            dependencies: ["SeerApp", "OfflineSync", "JellyfinClient", "SeerCore"]
        )
    ]
)
SWIFT

# SEER_VERIFY_SCRATCH and SEER_VERIFY_CACHE keep the build and package cache between runs.
CLANG_MODULE_CACHE_PATH="$verify_dir/clang-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$verify_dir/module-cache" \
xcrun swift test --package-path "$verify_dir" --disable-sandbox --jobs 3 \
    --scratch-path "${SEER_VERIFY_SCRATCH:-$verify_dir/build}" \
    --cache-path "${SEER_VERIFY_CACHE:-$verify_dir/cache}" --manifest-cache local "$@"
