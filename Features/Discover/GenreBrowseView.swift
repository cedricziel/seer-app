import Foundation
import JellyseerrClient
import os
import SeerCore
import SeerUI
import SwiftUI

/// View for browsing media by genre with pagination
struct GenreBrowseView: View {
    let genre: DiscoverGenre
    let mediaType: MediaTypeBadge.MediaType
    @ObservedObject var appState: AppState
    @StateObject private var viewModel: GenreBrowseViewModel

    init(genre: DiscoverGenre, mediaType: MediaTypeBadge.MediaType, appState: AppState) {
        self.genre = genre
        self.mediaType = mediaType
        self.appState = appState
        _viewModel = StateObject(wrappedValue: GenreBrowseViewModel(
            genre: genre,
            mediaType: mediaType,
            appState: appState
        ))
    }

    var body: some View {
        GenreBrowseContentView(viewModel: viewModel, appState: appState)
            .id(appState.serviceConfigurationID)
            .navigationTitle(genre.name)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
        #endif
    }
}

/// Internal content view
private struct GenreBrowseContentView: View {
    @ObservedObject var viewModel: GenreBrowseViewModel
    @ObservedObject var appState: AppState
    #if os(macOS)
        private let horizontalSizeClass: MediaSizeClass? = .regular
    #else
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @StateObject private var requests = RequestFlow()

    var body: some View {
        Group {
            if viewModel.isLoading, viewModel.results.isEmpty {
                LoadingView(message: "Loading...")
            } else if let error = viewModel.errorMessage, viewModel.results.isEmpty {
                ErrorView(error: error) {
                    Task { await viewModel.loadInitial() }
                }
            } else if viewModel.results.isEmpty {
                EmptyContentView(
                    title: "No Results",
                    systemImage: "film",
                    description: "No content found for this genre"
                )
            } else {
                resultsGrid
            }
        }
        .task(id: appState.serviceConfigurationID) {
            await viewModel.loadInitial()
        }
        .requestFlow(requests, provider: viewModel)
    }

    // MARK: - Results Grid

    private var resultsGrid: some View {
        ScrollView {
            LazyVGrid(columns: mediaGridColumns(horizontalSizeClass: horizontalSizeClass), spacing: 16) {
                ForEach(viewModel.results) { result in
                    SearchResultCard(
                        result: result,
                        canRequest4K: viewModel.canRequest4K(result),
                        onViewDetails: { requests.detail = result },
                        onRequest: { requests.request(result, using: viewModel) }
                    )
                    .onTapGesture {
                        requests.detail = result
                    }
                    .onAppear {
                        if result == viewModel.results.last {
                            Task {
                                await viewModel.loadMore()
                            }
                        }
                    }
                }
            }
            .padding()

            if viewModel.isLoadingMore {
                ProgressView()
                    .padding()
            }
        }
    }
}

// MARK: - GenreBrowseViewModel

@MainActor
final class GenreBrowseViewModel: ObservableObject, RequestFlowProvider {
    private static let logger = Logger(subsystem: "com.seer.app", category: "GenreBrowseViewModel")

    // MARK: - Published Properties

    @Published var results: [SearchResult] = []
    @Published var isLoading: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var errorMessage: String?

    @Published var currentPage: Int = 1
    @Published var totalPages: Int = 1

    // TV Details for season selection
    @Published var tvDetails: TVDetails?
    @Published var isLoadingTVDetails: Bool = false

    // MARK: - Private Properties

    private let genre: DiscoverGenre
    private let mediaType: MediaTypeBadge.MediaType
    private var service: JellyseerrService?
    private var serviceConfigurationID: AppState.ServiceConfigurationID?
    private var jellyseerrService: JellyseerrService? {
        if serviceConfigurationID != appState.serviceConfigurationID {
            setupService()
        }
        return service
    }

    private let appState: AppState
    private let session: URLSession?

    // MARK: - Initialization

    init(genre: DiscoverGenre, mediaType: MediaTypeBadge.MediaType, appState: AppState, session: URLSession? = nil) {
        self.genre = genre
        self.mediaType = mediaType
        self.appState = appState
        self.session = session
        setupService()
    }

    private func setupService() {
        service = nil
        serviceConfigurationID = appState.serviceConfigurationID
        results = []
        currentPage = 1
        totalPages = 1
        tvDetails = nil
        errorMessage = nil
        isLoading = false
        isLoadingMore = false
        isLoadingTVDetails = false
        guard let serverURL = appState.jellyseerrServerURL,
              let apiKey = appState.jellyseerrAPIKey
        else {
            return
        }

        service = JellyseerrService(serverURL: serverURL, apiKey: apiKey, session: session)
    }

    // MARK: - Public Methods

    func loadInitial() async {
        guard let service = jellyseerrService else {
            errorMessage = "Jellyseerr not configured"
            return
        }
        let configurationID = appState.serviceConfigurationID

        isLoading = true
        errorMessage = nil
        currentPage = 1

        do {
            let response: DiscoverResponse = if mediaType == .movie {
                try await service.getMoviesByGenre(genreId: genre.id, page: 1)
            } else {
                try await service.getTVByGenre(genreId: genre.id, page: 1)
            }

            guard configurationID == appState.serviceConfigurationID else { return }
            results = response.results
            totalPages = response.totalPages
        } catch {
            guard configurationID == appState.serviceConfigurationID else { return }
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }

    func loadMore() async {
        guard let service = jellyseerrService,
              currentPage < totalPages,
              !isLoadingMore
        else {
            return
        }
        let configurationID = appState.serviceConfigurationID

        isLoadingMore = true
        currentPage += 1

        do {
            let response: DiscoverResponse = if mediaType == .movie {
                try await service.getMoviesByGenre(genreId: genre.id, page: currentPage)
            } else {
                try await service.getTVByGenre(genreId: genre.id, page: currentPage)
            }

            guard configurationID == appState.serviceConfigurationID else { return }
            results.append(contentsOf: response.results)
        } catch {
            guard configurationID == appState.serviceConfigurationID else { return }
            currentPage -= 1
            Self.logger.debug("Failed to load more: \(error.localizedDescription)")
        }

        isLoadingMore = false
    }

    // MARK: - TV Details

    func loadTVDetails(tmdbId: Int) async {
        guard let service = jellyseerrService else { return }
        let configurationID = appState.serviceConfigurationID

        isLoadingTVDetails = true
        tvDetails = nil

        do {
            let details = try await service.getTVDetails(tmdbId: tmdbId)
            guard configurationID == appState.serviceConfigurationID else { return }
            tvDetails = details
        } catch {
            guard configurationID == appState.serviceConfigurationID else { return }
            Self.logger.debug("Failed to load TV details: \(error.localizedDescription)")
        }

        isLoadingTVDetails = false
    }

    func clearTVDetails() {
        tvDetails = nil
    }

    // MARK: - Request Media

    func requestMedia(_ result: SearchResult) async throws {
        guard let service = jellyseerrService else {
            throw JellyseerrService.JellyseerrError.notAuthenticated
        }

        _ = try await service.createRequest(
            mediaType: result.mediaType,
            mediaId: result.id
        )
    }

    func requestMediaWithOptions(
        _ result: SearchResult,
        seasons: [Int]? = nil,
        is4k: Bool = false
    ) async throws {
        guard let service = jellyseerrService else {
            throw JellyseerrService.JellyseerrError.notAuthenticated
        }

        _ = try await service.createRequest(
            mediaType: result.mediaType,
            mediaId: result.id,
            seasons: seasons.map(RequestedSeasons.numbers),
            is4k: is4k
        )
    }

    // MARK: - Computed Properties

    var userPermissions: UserPermissions {
        UserPermissions(rawValue: appState.jellyseerrUserPermissions)
    }

    var hasSeasons: Bool {
        guard let details = tvDetails,
              let seasons = details.seasons
        else {
            return false
        }
        return !seasons.isEmpty
    }

    var availableSeasons: [TVDetails.Season] {
        tvDetails?.seasons?.filter { $0.seasonNumber > 0 } ?? []
    }
}
