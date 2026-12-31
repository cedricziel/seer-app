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
        public let requests: [MediaRequest]?

        public typealias MediaStatus = JellyseerrClient.MediaRequest.MediaAvailabilityStatus

        public struct MediaRequest: Codable, Sendable, Hashable {
            public let id: Int
            public let status: Int
        }
    }

    /// Whether the server refuses requests for this media
    public var isBlocklisted: Bool {
        mediaInfo?.status == .blocklisted
    }

    /// Whether to offer a request action
    public var isRequestable: Bool {
        !isAvailable && !hasPendingRequest && !isBlocklisted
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
        status = try container.decodeIfPresent(Int.self, forKey: .status)
            .map { MediaStatus(serverValue: $0, isOverseerr: isOverseerr) }
        requests = try container.decodeIfPresent([MediaRequest].self, forKey: .requests)
    }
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
