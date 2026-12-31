#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/seer-request-tests.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Sources/JellyseerrClient" "$work/Sources/NotificationClient" "$work/Tests/NotificationClientTests"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "RequestRegression",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "JellyseerrClient"),
        .target(name: "NotificationClient", dependencies: ["JellyseerrClient"]),
        .testTarget(name: "NotificationClientTests", dependencies: ["NotificationClient", "JellyseerrClient"])
    ]
)
SWIFT
cp "$repo/Packages/JellyseerrClient/Sources/JellyseerrClient/Models/MediaRequest.swift" "$work/Sources/JellyseerrClient/"
for file in NotificationClient Core/NotificationManager Core/NotificationCenterClient Core/RequestOwnership \
    Core/NotificationCategories Models/CachedRequestStatus Models/NotificationPreferences Models/RequestPollState \
    Services/NotificationStore Services/RequestNotificationService Services/RequestStatusPoller; do
    cp "$repo/Packages/NotificationClient/Sources/NotificationClient/$file.swift" "$work/Sources/NotificationClient/"
done
for suite in NotificationManagerTests NotificationStoreTests NotificationStoreMigrationTests \
    RequestStatusPollerTests RequestPollingRetirementTests RequestPollDeliveryTests RequestOwnershipTests; do
    cp "$repo/Tests/NotificationClientTests/$suite.swift" "$work/Tests/NotificationClientTests/"
done
# Only the network client is replaced. Tests supply responses, titles and a notification center.
cat > "$work/Sources/JellyseerrClient/JellyseerrService.swift" <<'SWIFT'
import Foundation
public actor JellyseerrService {
    public enum Filter { case all }
    public enum Sort { case modified }
    public struct Details: Sendable { public let title: String, name: String }
    public struct User: Sendable { public let id: Int }
    public init(serverURL: URL, apiKey: String, session: URLSession? = nil) {}
    public func getRequests(take: Int, skip: Int, filter: Filter, sort: Sort) async throws -> RequestsResponse {
        fatalError("Tests must use controlled responses")
    }
    public func verifyAuth() async throws -> User {
        fatalError("Tests must use a controlled identity")
    }
    public func getMovieDetails(tmdbId: Int) async throws -> Details {
        fatalError("Tests must use controlled titles")
    }
    public func getTVDetails(tmdbId: Int) async throws -> Details {
        fatalError("Tests must use controlled titles")
    }
}
SWIFT
CLANG_MODULE_CACHE_PATH="$work/clang-cache" SWIFT_MODULECACHE_PATH="$work/swift-cache" \
xcrun swift test --package-path "$work" --scratch-path "$work/build" --cache-path "$work/cache"
