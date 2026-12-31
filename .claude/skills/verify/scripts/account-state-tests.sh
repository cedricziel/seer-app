#!/bin/sh
set -eu
repo_root=$(cd "$(dirname "$0")/../../../.." && pwd)
# Set SEER_VERIFY_DIR to a scratch directory outside the checkout to keep incremental build products.
if [ -n "${SEER_VERIFY_DIR:-}" ]; then
    verify_dir=$SEER_VERIFY_DIR
    rm -rf "$verify_dir/Sources" "$verify_dir/Tests"
else
    verify_dir=$(mktemp -d "${TMPDIR:-/tmp}/seer-account-verify.XXXXXX")
    trap 'rm -rf "$verify_dir"' EXIT HUP INT TERM
fi
core="$repo_root/Packages/SeerCore/Sources/SeerCore"
jellyfin="$repo_root/Packages/JellyfinClient/Sources/JellyfinClient"
fixtures="$repo_root/.claude/skills/verify/fixtures"
mkdir -p "$verify_dir/Sources/SeerCore" "$verify_dir/Sources/JellyfinClient" "$verify_dir/Sources/SeerUI" \
    "$verify_dir/Sources/SeerApp" "$verify_dir/Tests/AccountTests"
cp -p "$core"/AppState*.swift "$core/JellyseerrPermissions.swift" "$core/Models/ServerConfiguration.swift" \
    "$core/Services/ServerURLResolver.swift" "$core/Services/ServerInfoFetcher.swift" \
    "$core/Services/AuthSessionEvent.swift" "$core/Services/ServerDeletionEvent.swift" \
    "$core/Services/ActiveServerStore.swift" "$core/Services/InstallationIDStore.swift" "$core/AppIntents/SeerFocusFilter.swift" \
    "$core/AppIntents/ServerEntity.swift" "$core/AppIntents/ServerEntityQuery.swift" \
    "$core/AppIntents/AppIntentsContext.swift" \
    "$core/Utilities/WiFiNetworkStatus.swift" "$core/Onboarding/WelcomeStateResolver.swift" \
    "$fixtures/AccountDependencies.swift" "$verify_dir/Sources/SeerCore/"
cp -p "$jellyfin/BonjourDiscovery.swift" "$jellyfin/Models/AuthResponse.swift" \
    "$fixtures/AccountJellyfinService.swift" "$verify_dir/Sources/JellyfinClient/"
sed -e '/^import JellyfinAPI/d' -e '/^\/\/ MARK: - URLSession transport/,$d' \
    "$jellyfin/QuickConnectSession.swift" > "$verify_dir/Sources/JellyfinClient/QuickConnectSession.swift"
cp -p "$repo_root/Packages/SeerUI/Sources/SeerUI/Onboarding/WelcomeView.swift" "$verify_dir/Sources/SeerUI/"
cp -p "$repo_root/Features/Auth/OnboardingViewModel.swift" \
    "$repo_root/App/SeerApp/Onboarding/OnboardingManager.swift" "$verify_dir/Sources/SeerApp/"
cp -p "$repo_root/Tests/AuthFeatureTests/OnboardingViewModelTests.swift" \
    "$repo_root/Tests/AuthFeatureTests/OnboardingServerSelectionTests.swift" \
    "$repo_root/Tests/SeerCoreTests/AppIntents/SeerFocusFilterTests.swift" \
    "$repo_root/Tests/SeerCoreTests/InstallationIDStoreTests.swift" \
    "$repo_root"/Tests/AuthFeatureTests/AppState*Tests.swift "$verify_dir/Tests/AccountTests/"
cat > "$verify_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "AccountVerification", platforms: [.macOS(.v15)], targets: [
    .target(name: "SeerCore"),
    .target(name: "JellyfinClient", dependencies: ["SeerCore"]),
    .target(name: "SeerUI", dependencies: ["SeerCore"]),
    .target(name: "SeerApp", dependencies: ["SeerCore", "JellyfinClient", "SeerUI"]),
    .testTarget(name: "AccountTests", dependencies: ["SeerApp", "JellyfinClient", "SeerUI", "SeerCore"])
])
SWIFT
CLANG_MODULE_CACHE_PATH="$verify_dir/clang-cache" SWIFT_MODULECACHE_PATH="$verify_dir/swift-cache" \
xcrun swift test --package-path "$verify_dir" --disable-sandbox \
    --cache-path "$verify_dir/cache" --manifest-cache local --disable-swift-testing --jobs 4 "$@"
