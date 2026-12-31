import JellyseerrClient
import Kingfisher
import SeerCore
import SeerUI
import SwiftUI

/// View for discovering trending, upcoming, and genre-based content via Jellyseerr
struct DiscoverView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        DiscoverContentView(appState: appState)
            .id(appState.serviceConfigurationID)
    }
}

/// Internal view that creates the view model with the correct AppState
private struct DiscoverContentView: View {
    @ObservedObject var appState: AppState
    @StateObject private var viewModel: DiscoverViewModel

    @StateObject private var requests = RequestFlow()

    init(appState: AppState) {
        self.appState = appState
        _viewModel = StateObject(wrappedValue: DiscoverViewModel(appState: appState))
    }

    var body: some View {
        NavigationStack {
            Group {
                if !viewModel.isJellyseerrConfigured {
                    notConfiguredView
                } else if viewModel.isLoading, !viewModel.hasContent {
                    LoadingView(message: "Loading...")
                } else if let error = viewModel.errorMessage, !viewModel.hasContent {
                    ErrorView(error: error) {
                        Task { await viewModel.refresh() }
                    }
                } else {
                    discoverContentView
                }
            }
            .navigationTitle("Discover")
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ServerSwitcherButton()
                }
                #if os(macOS)
                    ToolbarItem(placement: .automatic) {
                        SettingsButton()
                    }
                #else
                    ToolbarItem(placement: .topBarTrailing) {
                        SettingsButton()
                    }
                #endif
            }
            .requestFlow(requests, provider: viewModel)
        }
        .task {
            if !viewModel.hasContent {
                await viewModel.loadInitialData()
            }
        }
    }

    // MARK: - Not Configured View

    private var notConfiguredView: some View {
        JellyseerrConnectPrompt(
            title: "Discover Movies & Shows",
            description: "Connect Jellyseerr to browse trending content and request new media.",
            onSuccess: {}
        )
    }

    // MARK: - Discover Content

    private var discoverContentView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if let error = viewModel.errorMessage {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(error)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await viewModel.refresh() }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.isLoading)
                    }
                    .padding(.horizontal)
                }

                // Trending
                if viewModel.isLoadingTrending, viewModel.trending.isEmpty {
                    SkeletonCardRow(title: "Trending", cardCount: 5, cardWidth: 140)
                } else if !viewModel.trending.isEmpty {
                    trendingSection
                }

                // Upcoming Movies
                if viewModel.isLoadingUpcomingMovies, viewModel.upcomingMovies.isEmpty {
                    SkeletonCardRow(title: "Upcoming Movies", cardCount: 5, cardWidth: 140)
                } else if !viewModel.upcomingMovies.isEmpty {
                    upcomingMoviesSection
                }

                // Upcoming TV Shows
                if viewModel.isLoadingUpcomingTV, viewModel.upcomingTV.isEmpty {
                    SkeletonCardRow(title: "Upcoming TV Shows", cardCount: 5, cardWidth: 140)
                } else if !viewModel.upcomingTV.isEmpty {
                    upcomingTVSection
                }

                // Movie Genres
                if viewModel.isLoadingGenres, viewModel.movieGenres.isEmpty {
                    SkeletonCardRow(title: "Movie Genres", cardCount: 4, cardWidth: 200, aspectRatio: 16 / 9)
                } else if !viewModel.movieGenres.isEmpty {
                    movieGenresSection
                }

                // TV Genres
                if !viewModel.tvGenres.isEmpty {
                    tvGenresSection
                }
            }
            .padding(.vertical)
        }
        .refreshable {
            await viewModel.refresh()
        }
    }

    // MARK: - Content Sections

    private var trendingSection: some View {
        MediaCardRow(title: "Trending") {
            ForEach(viewModel.trending) { result in
                searchResultCard(for: result)
            }
        }
    }

    private var upcomingMoviesSection: some View {
        MediaCardRow(title: "Upcoming Movies") {
            ForEach(viewModel.upcomingMovies) { result in
                searchResultCard(for: result)
            }
        }
    }

    private var upcomingTVSection: some View {
        MediaCardRow(title: "Upcoming TV Shows") {
            ForEach(viewModel.upcomingTV) { result in
                searchResultCard(for: result)
            }
        }
    }

    private var movieGenresSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Movie Genres")
                .font(.title2)
                .fontWeight(.bold)
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(viewModel.movieGenres) { genre in
                        NavigationLink(value: GenreDestination(genre: genre, mediaType: .movie)) {
                            genreCard(for: genre)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
        .navigationDestination(for: GenreDestination.self) { destination in
            GenreBrowseView(
                genre: destination.genre,
                mediaType: destination.mediaType,
                appState: appState
            )
        }
    }

    private var tvGenresSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("TV Genres")
                .font(.title2)
                .fontWeight(.bold)
                .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(viewModel.tvGenres) { genre in
                        NavigationLink(value: GenreDestination(genre: genre, mediaType: .tvShow)) {
                            genreCard(for: genre)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: - Card Views

    private func searchResultCard(for result: SearchResult) -> some View {
        Button {
            requests.detail = result
        } label: {
            SearchResultCard(
                result: result,
                canRequest4K: viewModel.canRequest4K(result),
                onViewDetails: { requests.detail = result },
                onRequest: { requests.request(result, using: viewModel) }
            )
            .frame(width: 140)
        }
        .buttonStyle(.plain)
    }

    private func genreCard(for genre: DiscoverGenre) -> some View {
        ZStack(alignment: .bottomLeading) {
            // Backdrop image
            if let url = genre.backdropURL() {
                KFImage(url)
                    .resizable()
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: 200, height: 112)
                    .clipped()
            } else {
                Rectangle()
                    .fill(Color.mediaPlaceholder)
                    .frame(width: 200, height: 112)
            }

            // Gradient overlay
            LinearGradient(
                colors: [.clear, .black.opacity(0.7)],
                startPoint: .top,
                endPoint: .bottom
            )

            // Genre name
            Text(genre.name)
                .font(.headline)
                .fontWeight(.semibold)
                .foregroundStyle(.white)
                .shadow(radius: 2)
                .padding(12)
        }
        .frame(width: 200, height: 112)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(genre.name) genre")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Supporting Types

/// Navigation destination for genre browsing
struct GenreDestination: Hashable {
    let genre: DiscoverGenre
    let mediaType: MediaTypeBadge.MediaType
}

#Preview {
    DiscoverView()
        .environmentObject(AppState())
}
