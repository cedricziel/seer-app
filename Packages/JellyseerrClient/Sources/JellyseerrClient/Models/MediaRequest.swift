import Foundation

/// Represents a media request in Jellyseerr
public struct MediaRequest: Identifiable, Codable, Sendable, Hashable {
    public let id: Int
    public let status: RequestStatus
    public let createdAt: String
    public let updatedAt: String
    public let type: RequestType
    public let is4k: Bool
    public let serverId: Int?
    public let profileId: Int?
    public let rootFolder: String?
    public let languageProfileId: Int?
    public let tags: [Int]?
    public let media: MediaDetails
    public let requestedBy: User
    public let modifiedBy: User?
    public let seasons: [SeasonRequest]?

    /// Raw values follow Seerr's `MediaRequestStatus`.
    public enum RequestStatus: Int, Codable, Sendable {
        /// A status this client does not know; one must not fail a whole list.
        case unknown = 0
        case pending = 1
        case approved = 2
        case declined = 3
        case failed = 4
        case completed = 5

        public init(from decoder: Decoder) throws {
            let rawValue = try decoder.singleValueContainer().decode(Int.self)
            self = Self(rawValue: rawValue) ?? .unknown
        }

        public var displayName: String {
            switch self {
            case .unknown: "Unknown"
            case .pending: "Pending"
            case .approved: "Approved"
            case .declined: "Declined"
            case .failed: "Failed"
            case .completed: "Completed"
            }
        }

        public var iconName: String {
            switch self {
            case .unknown: "questionmark.circle"
            case .pending: "clock"
            case .approved: "checkmark.circle"
            case .declined: "xmark.circle"
            case .failed: "exclamationmark.triangle"
            case .completed: "checkmark.seal.fill"
            }
        }
    }

    public enum RequestType: String, Codable, Sendable {
        case movie
        case tvShow = "tv"
    }

    public struct MediaDetails: Codable, Sendable, Hashable {
        public let id: Int
        public let tmdbId: Int?
        public let tvdbId: Int?
        public let status: Int?
        public let status4k: Int?
        public let mediaType: String?
        public let externalServiceId: Int?
        public let externalServiceSlug: String?
        // Additional fields for media info (may be populated)
        public let title: String?
        public let name: String?
        public let originalTitle: String?
        public let posterPath: String?

        public var displayMediaType: String {
            switch mediaType {
            case "movie": "Movie"
            case "tv": "TV Show"
            default: mediaType ?? "Unknown"
            }
        }

        /// Returns the display title (title for movies, name for TV)
        public var displayTitle: String? {
            title ?? name ?? originalTitle
        }

        /// Media availability status
        public var availabilityStatus: MediaAvailabilityStatus {
            MediaAvailabilityStatus(rawValue: status ?? 1) ?? .unknown
        }
    }

    /// Media availability status from Jellyseerr
    public enum MediaAvailabilityStatus: Int, Codable, Sendable {
        case unknown = 1
        case pending = 2
        case processing = 3
        case partiallyAvailable = 4
        case available = 5
        case blocklisted = 6
        case deleted = 7

        /// Jellyseerr and Seerr send 6 for blocklisted and 7 for deleted. Overseerr sends 6 for deleted.
        init(serverValue: Int, isOverseerr: Bool) {
            if isOverseerr, serverValue == 6 {
                self = .deleted
            } else {
                self = Self(rawValue: serverValue) ?? .unknown
            }
        }

        public var displayName: String {
            switch self {
            case .unknown: "Unknown"
            case .pending: "Pending"
            case .processing: "Downloading"
            case .partiallyAvailable: "Partially Available"
            case .available: "Available"
            case .blocklisted: "Blocklisted"
            case .deleted: "Deleted"
            }
        }

        public var iconName: String {
            switch self {
            case .unknown: "questionmark.circle"
            case .pending: "clock"
            case .processing: "arrow.down.circle"
            case .partiallyAvailable: "circle.lefthalf.filled"
            case .available: "checkmark.circle.fill"
            case .blocklisted: "nosign"
            case .deleted: "trash"
            }
        }
    }

    public struct User: Codable, Sendable, Hashable {
        public let id: Int
        public let email: String?
        public let username: String?
        public let plexToken: String?
        public let plexUsername: String?
        public let jellyfinUsername: String?
        public let jellyfinUserId: String?
        public let avatar: String?
        public let permissions: Int?
        public let userType: Int?
        public let createdAt: String?
        public let updatedAt: String?
        public let requestCount: Int?

        public var displayName: String {
            jellyfinUsername ?? plexUsername ?? username ?? email ?? "Unknown User"
        }
    }

    public struct SeasonRequest: Codable, Sendable, Hashable {
        public let id: Int
        public let seasonNumber: Int
        public let status: Int
    }

    public var createdDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: createdAt)
    }

    /// Formatted creation date
    public var formattedCreatedAt: String {
        if let date = createdDate {
            let displayFormatter = DateFormatter()
            displayFormatter.dateStyle = .medium
            displayFormatter.timeStyle = .short
            return displayFormatter.string(from: date)
        }
        return createdAt
    }
}

public extension MediaRequest.MediaDetails {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isOverseerr = try decoder.isOverseerrMedia
        func status(_ key: CodingKeys) throws -> Int? {
            try container.decodeIfPresent(Int.self, forKey: key)
                .map { MediaRequest.MediaAvailabilityStatus(serverValue: $0, isOverseerr: isOverseerr).rawValue }
        }
        id = try container.decode(Int.self, forKey: .id)
        tmdbId = try container.decodeIfPresent(Int.self, forKey: .tmdbId)
        tvdbId = try container.decodeIfPresent(Int.self, forKey: .tvdbId)
        self.status = try status(.status)
        status4k = try status(.status4k)
        mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType)
        externalServiceId = try container.decodeIfPresent(Int.self, forKey: .externalServiceId)
        externalServiceSlug = try container.decodeIfPresent(String.self, forKey: .externalServiceSlug)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        originalTitle = try container.decodeIfPresent(String.self, forKey: .originalTitle)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
    }
}

extension Decoder {
    /// Jellyseerr and Seerr send `jellyfinMediaId`, even when null, with every media entry. Overseerr never does.
    var isOverseerrMedia: Bool {
        get throws {
            try !container(keyedBy: MediaServerKeys.self).contains(.jellyfinMediaId)
        }
    }
}

private enum MediaServerKeys: CodingKey {
    case jellyfinMediaId
}

/// Response wrapper for requests endpoint
public struct RequestsResponse: Codable, Sendable {
    public let pageInfo: PageInfo
    public let results: [MediaRequest]

    public struct PageInfo: Codable, Sendable {
        public let pages: Int
        public let pageSize: Int
        public let results: Int
        public let page: Int
    }
}

/// Which seasons of a show to request
public enum RequestedSeasons: Encodable, Sendable, Equatable {
    /// The server picks every season with episodes that is not requested yet, leaving out specials
    case all
    case numbers([Int])

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .all: try container.encode("all")
        case let .numbers(numbers): try container.encode(numbers)
        }
    }
}

/// Request body for creating a new request
public struct CreateRequestBody: Encodable, Sendable {
    public let mediaType: String
    public let mediaId: Int
    public let tvdbId: Int?
    public let seasons: RequestedSeasons?
    public let is4k: Bool

    public init(
        mediaType: String, mediaId: Int, tvdbId: Int? = nil, seasons: RequestedSeasons? = nil, is4k: Bool = false
    ) {
        self.mediaType = mediaType
        self.mediaId = mediaId
        self.tvdbId = tvdbId
        self.seasons = seasons
        self.is4k = is4k
    }
}
