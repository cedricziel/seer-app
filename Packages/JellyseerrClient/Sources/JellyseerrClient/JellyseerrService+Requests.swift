public extension JellyseerrService {
    /// Request a movie, or every season of a show
    func requestEverything(_ result: SearchResult) async throws -> MediaRequest {
        try await createRequest(
            mediaType: result.mediaType,
            mediaId: result.id,
            seasons: result.mediaType == .tvShow ? .all : nil
        )
    }
}
