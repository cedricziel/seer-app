import Foundation
import JellyfinClient

/// Title and subtitle text for a card in the "Recently Added" row.
///
/// Jellyfin's latest-media feed returns individual episodes, whose `name` only
/// identifies the episode. Episodes therefore promote their series to the
/// card title and keep the season/episode number plus the episode title in the
/// subtitle, so the show stays recognisable in the row.
struct RecentlyAddedCardText: Equatable {
    let title: String
    let subtitle: String?

    private static let unavailableOfflineText = "Not downloaded"

    init(item: MediaItem, isUnavailableOffline: Bool = false) {
        guard item.type == .episode else {
            title = item.name
            subtitle = isUnavailableOffline ? Self.unavailableOfflineText : item.year.map(String.init)
            return
        }

        title = item.seriesName.map { $0.isEmpty ? item.name : $0 } ?? item.name
        guard !isUnavailableOffline else {
            subtitle = Self.unavailableOfflineText
            return
        }
        subtitle = Self.episodeSubtitle(for: item)
    }

    /// "S2E5 · Episode Title". The episode title is omitted when it is empty
    /// or identical to the series name, which would otherwise read as a
    /// duplicate of the card title.
    private static func episodeSubtitle(for item: MediaItem) -> String? {
        var parts: [String] = []
        if let label = episodeNumberLabel(for: item) {
            parts.append(label)
        }
        if !item.name.isEmpty, item.name != item.seriesName {
            parts.append(item.name)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func episodeNumberLabel(for item: MediaItem) -> String? {
        switch (item.parentIndexNumber, item.indexNumber) {
        case let (season?, episode?): "S\(season)E\(episode)"
        case let (season?, nil): "S\(season)"
        case let (nil, episode?): "E\(episode)"
        case (nil, nil): nil
        }
    }
}
