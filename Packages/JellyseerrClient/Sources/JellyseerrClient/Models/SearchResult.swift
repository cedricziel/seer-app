import Foundation

/// Represents a search result from Jellyseerr/TMDB
public struct SearchResult: Identifiable, Codable, Sendable, Hashable {
    public let id: Int
    public let mediaType: MediaType
    public let title: String?
    public let name: String?
    public let originalTitle: String?
    public let originalName: String?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let releaseDate: String?
    public let firstAirDate: String?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let popularity: Double?
    public let originalLanguage: String?
    public let genreIds: [Int]?
    public let mediaInfo: MediaInfo?

    public enum MediaType: String, Codable, Sendable {
        case movie
        case tvShow = "tv"
        case person
    }

    public struct MediaInfo: Codable, Sendable, Hashable {
        public let id: Int?
        public let tmdbId: Int?
        public let tvdbId: Int?
        public let status: MediaStatus?
        public var status4k: MediaStatus?
        public let requests: [MediaRequest]?
        /// Seasons of a show that the server tracks. Only the details endpoint sends them.
        public var seasons: [Season]?

        public typealias MediaStatus = JellyseerrClient.MediaRequest.MediaAvailabilityStatus

        public struct MediaRequest: Codable, Sendable, Hashable {
            public let id: Int
            public let status: Int
            public var is4k: Bool?
            public var seasons: [RequestedSeason]?
        }

        public struct RequestedSeason: Codable, Sendable, Hashable {
            public let seasonNumber: Int
            public let status: Int
        }

        public struct Season: Codable, Sendable, Hashable {
            public let seasonNumber: Int
            public let status: MediaStatus?
            public let status4k: MediaStatus?
        }

        /// Seasons the server does not accept another request for.
        func coveredSeasons(is4k: Bool) -> Set<Int> {
            // Declined (3) and completed (5) requests no longer hold their seasons.
            let requested = (requests ?? [])
                .filter { ($0.is4k ?? false) == is4k && $0.status != 3 && $0.status != 5 }
                .flatMap { $0.seasons ?? [] }
                .filter { $0.status != 5 }
                .map(\.seasonNumber)
            let tracked = (seasons ?? [])
                .filter { season in
                    let status = (is4k ? season.status4k : season.status) ?? .unknown
                    return status != .unknown && status != .deleted
                }
                .map(\.seasonNumber)
            return Set(requested + tracked)
        }
    }

    /// Whether the server refuses requests for this media
    public var isBlocklisted: Bool {
        mediaInfo?.status == .blocklisted
    }

    /// Whether this quality can still be requested. A pending or partly available show
    /// may have further seasons, which only its details can tell.
    public func isRequestable(is4k: Bool) -> Bool {
        guard !isBlocklisted else { return false }
        let status = (is4k ? mediaInfo?.status4k : mediaInfo?.status) ?? .unknown
        return switch status {
        case .unknown, .deleted: true
        case .pending, .processing, .partiallyAvailable: mediaType == .tvShow
        case .available, .blocklisted: false
        }
    }

    /// Whether to offer a request action
    public func canRequest(allows4K: Bool, details: TVDetails? = nil) -> Bool {
        (allows4K ? [false, true] : [false]).contains { is4k in
            isRequestable(is4k: is4k) && details?.hasNoOpenSeasons(is4k: is4k) != true
        }
    }

    /// Selects a requestable result, requiring the supplied media type when present.
    public static func requestMatch(in results: [SearchResult], mediaType: MediaType?) -> SearchResult? {
        results.first { result in
            result.mediaType != .person && (mediaType == nil || result.mediaType == mediaType)
        }
    }

    /// Display title (handles both movies and TV shows)
    public var displayTitle: String {
        title ?? name ?? originalTitle ?? originalName ?? "Unknown"
    }

    /// Display year from release date or first air date
    public var displayYear: String? {
        let dateString = releaseDate ?? firstAirDate
        guard let dateString, dateString.count >= 4 else { return nil }
        return String(dateString.prefix(4))
    }

    /// Full poster URL
    public func posterURL(size: String = "w500") -> URL? {
        guard let posterPath else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(posterPath)")
    }

    /// Full backdrop URL
    public func backdropURL(size: String = "w1280") -> URL? {
        guard let backdropPath else { return nil }
        return URL(string: "https://image.tmdb.org/t/p/\(size)\(backdropPath)")
    }

    /// Whether this media is already available
    public var isAvailable: Bool {
        mediaInfo?.status == .available
    }

    /// Whether this media has a pending request
    public var hasPendingRequest: Bool {
        guard let status = mediaInfo?.status else { return false }
        return status == .pending || status == .processing
    }
}

public extension SearchResult.MediaInfo {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int.self, forKey: .id)
        tmdbId = try container.decodeIfPresent(Int.self, forKey: .tmdbId)
        tvdbId = try container.decodeIfPresent(Int.self, forKey: .tvdbId)
        let isOverseerr = try decoder.isOverseerrMedia
        func mediaStatus(_ value: Int?) -> MediaStatus? {
            value.map { MediaStatus(serverValue: $0, isOverseerr: isOverseerr) }
        }
        status = try mediaStatus(container.decodeIfPresent(Int.self, forKey: .status))
        status4k = try mediaStatus(container.decodeIfPresent(Int.self, forKey: .status4k))
        requests = try container.decodeIfPresent([MediaRequest].self, forKey: .requests)
        seasons = try container.decodeIfPresent([ServerSeason].self, forKey: .seasons)?.map {
            Season(
                seasonNumber: $0.seasonNumber,
                status: mediaStatus($0.status),
                status4k: mediaStatus($0.status4k)
            )
        }
    }
}

public extension TVDetails {
    /// Regular seasons with episodes that can still be requested in this quality
    func openSeasons(is4k: Bool) -> [Season] {
        let covered = mediaInfo?.coveredSeasons(is4k: is4k) ?? []
        return regularSeasons.filter { !covered.contains($0.seasonNumber) }
    }

    /// Whether every regular season is already covered. False when no seasons are known.
    func hasNoOpenSeasons(is4k: Bool) -> Bool {
        !regularSeasons.isEmpty && openSeasons(is4k: is4k).isEmpty
    }

    private var regularSeasons: [Season] {
        (seasons ?? []).filter { $0.seasonNumber > 0 && $0.episodeCount != 0 }
    }
}

/// A season as sent, before its status numbers are read for the server's flavour.
private struct ServerSeason: Decodable {
    let seasonNumber: Int
    let status: Int?
    let status4k: Int?
}

/// Response wrapper for search endpoint
public struct SearchResponse: Codable, Sendable {
    public let page: Int
    public let totalPages: Int
    public let totalResults: Int
    public let results: [SearchResult]
}

public extension SearchResponse {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        page = try container.decode(Int.self, forKey: .page)
        totalPages = try container.decode(Int.self, forKey: .totalPages)
        totalResults = try container.decode(Int.self, forKey: .totalResults)
        results = try container.decode([KnownTypeResult].self, forKey: .results).compactMap(\.result)
    }
}

/// Skips media types this app does not know, such as collections.
private struct KnownTypeResult: Decodable {
    let result: SearchResult?

    private enum CodingKeys: CodingKey {
        case mediaType
    }

    init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .mediaType)
        result = SearchResult.MediaType(rawValue: type) == nil ? nil : try SearchResult(from: decoder)
    }
}
