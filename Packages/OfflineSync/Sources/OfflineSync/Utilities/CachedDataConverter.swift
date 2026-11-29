import Foundation
import JellyfinClient
import SeerCore

/// Utility for converting between cached and live data types
public struct CachedDataConverter {
    public init() {}

    /// Converts a CachedMediaItem to MediaItem for display
    public func convertToMediaItem(_ cached: CachedMediaItem) -> MediaItem {
        MediaItem(
            id: cached.id,
            name: cached.name,
            overview: cached.overview,
            year: cached.year,
            communityRating: cached.communityRating,
            officialRating: cached.officialRating,
            runTimeTicks: cached.runTimeTicks,
            type: MediaItem.MediaType(rawValue: cached.mediaType) ?? .unknown,
            seriesName: cached.seriesName,
            seriesId: cached.seriesId,
            seasonName: cached.seasonName,
            indexNumber: cached.indexNumber,
            parentIndexNumber: cached.parentIndexNumber,
            premiereDate: cached.premiereDate,
            userData: convertToUserData(cached)
        )
    }

    /// Converts cached user data to MediaItem.UserData
    ///
    /// Built directly rather than through a JSON round-trip: `UserData` encodes
    /// `lastPlayedDate` as a number, so an ISO-8601 string failed to decode and
    /// silently discarded the whole payload, including playback position.
    public func convertToUserData(_ cached: CachedMediaItem) -> MediaItem.UserData {
        MediaItem.UserData(
            playbackPositionTicks: cached.playbackPositionTicks,
            playCount: cached.playCount,
            isFavorite: cached.isFavorite,
            played: cached.isPlayed,
            lastPlayedDate: cached.lastPlayedDate
        )
    }

    /// Converts a CachedLibrary to Library for display
    public func convertToLibrary(_ cached: CachedLibrary) -> Library? {
        let json: [String: Any] = [
            "Id": cached.id,
            "Name": cached.name,
            "CollectionType": cached.collectionType ?? ""
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let library = try? JSONDecoder().decode(Library.self, from: data)
        else {
            return nil
        }
        return library
    }

    /// Creates UserData from raw values
    public func createUserData(
        playbackPositionTicks: Int64?,
        playCount: Int?,
        isFavorite: Bool?,
        played: Bool?,
        lastPlayedDate: Date?
    ) -> MediaItem.UserData {
        MediaItem.UserData(
            playbackPositionTicks: playbackPositionTicks,
            playCount: playCount,
            isFavorite: isFavorite,
            played: played,
            lastPlayedDate: lastPlayedDate
        )
    }
}
