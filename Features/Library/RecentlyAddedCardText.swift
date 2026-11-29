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

        let seriesName = item.seriesName.flatMap { $0.isEmpty ? nil : $0 }
        title = seriesName ?? item.name
        guard !isUnavailableOffline else {
            subtitle = Self.unavailableOfflineText
            return
        }
        subtitle = Self.episodeSubtitle(for: item, seriesName: seriesName)
    }

    /// "S2E5 · Episode Title". The episode title is omitted when the card
    /// title already shows it, either because there is no series name or
    /// because the episode is named after its series.
    private static func episodeSubtitle(for item: MediaItem, seriesName: String?) -> String? {
        var parts: [String] = []
        if let label = episodeNumberLabel(for: item) {
            parts.append(label)
        }
        if let seriesName, !item.name.isEmpty, item.name != seriesName {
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
