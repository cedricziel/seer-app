import DownloadClient
import JellyfinClient
import JellyseerrClient
import NotificationClient
import OfflineSync
import PlaybackClient
import SeerCore
import SeerUI
import SwiftData
import SwiftUI

/// Indicates whether a media item came from the library or search results
enum MediaItemSource {
    case library // From Jellyfin library (already exists)
    case search // From Jellyseerr search (requestable)
}

/// Detail view for a media item
struct MediaDetailView: View {
    let item: MediaItem
    let source: MediaItemSource
    @ObservedObject var viewModel: LibraryViewModel
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var networkMonitor: NetworkMonitor
    @EnvironmentObject var appState: AppState

    @Environment(DownloadManager.self) var downloadManager: DownloadManager?
    @Environment(NotificationManager.self) var notificationManager: NotificationManager?

    @State private var isRequestingMedia: Bool = false
    @State private var requestError: String?
    @State private var showRequestSuccess: Bool = false
    @State var seriesViewModel: SeriesDetailViewModel?
    @State var showPlayer: Bool = false
    @State var selectedEpisodeForPlayback: MediaItem?
    @State var downloadFeedback = DownloadActionFeedback()
    @State var downloadState: DownloadButtonState = .notDownloaded
    @State var episodeDownloadStates: [String: DownloadButtonState] = [:]
    @State var selectedEpisodeForDetail: MediaItem?
    @State var showEpisodeDetail: Bool = false
    @State private var detailedItem: MediaItem?
    @State var isOverviewExpanded: Bool = false

    /// The item to display - uses detailed item if available, otherwise falls back to passed item
    var displayItem: MediaItem {
        detailedItem ?? item
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(tvOS)
                    // tvOS: headerSection renders the full-bleed backdrop head
                    // (title, meta, rating and actions overlaid on it).
                    headerSection

                    contentSections
                        .padding()
                #else
                    // Backdrop
                    BackdropImage(url: viewModel.imageURL(for: item, type: .backdrop))

                    // Title and metadata. Rendered directly below the backdrop
                    // (no intervening padding) so its own negative top padding
                    // achieves the full ~56pt poster/backdrop overlap.
                    headerSection
                        .padding(.horizontal)

                    // Content
                    VStack(alignment: .leading, spacing: 16) {
                        // Play button (for movies and episodes from library)
                        if source == .library, item.type == .movie || item.type == .episode {
                            playButton
                        } else if source == .library, item.type == .series {
                            seriesPrimaryActionButton
                        }

                        contentSections
                    }
                    .padding()
                    #if os(macOS)
                        .frame(maxWidth: 960)
                        .frame(maxWidth: .infinity)
                    #endif
                #endif
            }
        }
        #if !os(tvOS)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        #endif
            .task {
                // Fetch detailed item info with MediaSources for format info
                if source == .library, item.isPlayable {
                    detailedItem = await viewModel.getItemDetails(id: item.id)
                }

                // Load series details
                guard item.type == .series, source == .library else { return }
                seriesViewModel = SeriesDetailViewModel(series: item, appState: appState)
                seriesViewModel?.setupOfflineSync(modelContext: modelContext, networkMonitor: networkMonitor)
                await seriesViewModel?.loadSeasons()
            }
            .downloadErrorAlert(downloadFeedback, isActive: !showEpisodeDetail)
            .alert("Request Submitted", isPresented: $showRequestSuccess) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your request has been submitted successfully.")
            }
            .alert("Request Failed", isPresented: .init(
                get: { requestError != nil },
                set: {
                    if !$0 {
                        requestError = nil
                    }
                }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(requestError ?? "An error occurred")
            }
            .playerCover(isPresented: $showPlayer) {
                let playbackItem = MediaPlaybackSelection.item(
                    original: item,
                    detailedItem: detailedItem,
                    selectedEpisode: selectedEpisodeForPlayback
                )
                VideoPlayerView(
                    item: playbackItem,
                    appState: appState,
                    startPositionTicks: playbackItem.userData?.playbackPositionTicks ?? 0,
                    onPiPStart: { showPlayer = false }
                )
            }
            .onChange(of: showPlayer) { _, isShowing in
                if !isShowing {
                    selectedEpisodeForPlayback = nil
                }
            }
        #if os(tvOS)
            .navigationDestination(isPresented: $showEpisodeDetail) {
                episodeDetailDestination
            }
        #else
            .sheet(isPresented: $showEpisodeDetail) {
                episodeDetailDestination
            }
        #endif
    }

    /// The episode detail screen content, shared between the iOS/iPadOS
    /// `.sheet` presentation and the tvOS pushed `.navigationDestination`.
    @ViewBuilder
    private var episodeDetailDestination: some View {
        if let episode = selectedEpisodeForDetail {
            EpisodeDetailSheet(
                episode: episode,
                imageURL: viewModel.imageURL(for: episode, type: .primary),
                downloadState: episodeDownloadStates[episode.id] ?? .notDownloaded,
                onPlay: {
                    showEpisodeDetail = false
                    selectedEpisodeForPlayback = episode
                    showPlayer = true
                },
                onDownload: {
                    Task { await downloadEpisode(episode) }
                }
            )
            .downloadErrorAlert(downloadFeedback)
        }
    }

    /// Whether the item has playback progress
    var hasProgress: Bool {
        guard let ticks = displayItem.userData?.playbackPositionTicks else { return false }
        return ticks > 0
    }

    // MARK: - Series Primary Action

    /// "Resume S# · E#" primary action for a series, shown in the same
    /// position `playButton` occupies for movies/episodes. Recomputed from
    /// the currently selected season chip each time it renders, so it
    /// updates — and hides — as the user browses seasons. Hidden entirely
    /// when the selected season has no next-up episode (e.g. fully watched).
    @ViewBuilder
    var seriesPrimaryActionButton: some View {
        if let seriesViewModel,
           let selectedSeasonID = seriesViewModel.selectedSeasonID,
           let nextUp = seriesViewModel.nextUpEpisode(for: selectedSeasonID) {
            let season = seriesViewModel.seasons.first { $0.id == selectedSeasonID }
            Button {
                selectedEpisodeForPlayback = nextUp
                showPlayer = true
            } label: {
                HStack {
                    Image(systemName: "play.fill")
                    Text(seriesResumeLabel(season: season, episode: nextUp))
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.accentColor)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func seriesResumeLabel(season: MediaItem?, episode: MediaItem) -> String {
        var parts: [String] = []
        if let seasonNumber = season?.indexNumber {
            parts.append("S\(seasonNumber)")
        }
        if let episodeNumber = episode.indexNumber {
            parts.append("E\(episodeNumber)")
        }
        return parts.isEmpty ? "Resume" : "Resume \(parts.joined(separator: " · "))"
    }

    // MARK: - Content Sections

    /// Overview, format, genres, cast, seasons and request sections shared
    /// by both the iOS/iPadOS and tvOS header layouts.
    @ViewBuilder
    private var contentSections: some View {
        // Overview
        if let overview = item.overview {
            overviewSection(overview)
        }

        // Format Info (for playable items)
        if source == .library, item.isPlayable {
            formatInfoSection
        }

        // Details (movies only)
        if item.type == .movie, source == .library {
            detailsSection
        }

        // Genres
        if let genres = item.genres, !genres.isEmpty {
            genresSection(genres)
        }

        // Cast
        if let people = item.people, !people.isEmpty {
            castSection(people)
        }

        // Seasons section for TV series from library
        if item.type == .series, source == .library {
            seasonsSection
        }

        // Request Button (only for search results, if Jellyseerr is configured)
        if source == .search, appState.jellyseerrServerURL != nil {
            requestSection
        }
    }

    // MARK: - Request Section

    private var requestSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .padding(.vertical, 8)

            Button(action: {
                Task {
                    await requestMedia()
                }
            }, label: {
                HStack {
                    if isRequestingMedia {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                    } else {
                        Image(systemName: "plus.circle.fill")
                    }
                    Text(isRequestingMedia ? "Requesting..." : "Request in Jellyseerr")
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.accentColor)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            })
            .disabled(isRequestingMedia)
        }
    }

    // MARK: - Actions

    private func requestMedia() async {
        guard let serverURL = appState.jellyseerrServerURL,
              let apiKey = appState.jellyseerrAPIKey
        else {
            requestError = "Jellyseerr not configured"
            return
        }

        // Get TMDB ID from provider IDs
        guard let tmdbIDString = item.providerIds?["Tmdb"],
              let tmdbID = Int(tmdbIDString)
        else {
            requestError = "Unable to find TMDB ID for this media"
            return
        }

        isRequestingMedia = true

        do {
            let service = JellyseerrService(serverURL: serverURL, apiKey: apiKey)
            _ = try await service.createRequest(
                mediaType: item.type == .movie ? .movie : .tvShow,
                mediaId: tmdbID
            )
            showRequestSuccess = true
            notificationManager?.promptForPermission()
        } catch {
            requestError = error.localizedDescription
        }

        isRequestingMedia = false
    }
}

#Preview {
    NavigationStack {
        MediaDetailView(
            item: MediaItem(
                id: "1",
                name: "Test Movie",
                originalTitle: nil,
                overview: "This is a test movie description that explains what the movie is about.",
                year: 2024,
                communityRating: 8.5,
                officialRating: "PG-13",
                runTimeTicks: 72_000_000_000,
                type: .movie,
                seriesName: nil,
                seriesId: nil,
                seasonName: nil,
                indexNumber: nil,
                parentIndexNumber: nil,
                premiereDate: nil,
                endDate: nil,
                isFolder: false,
                playedPercentage: nil,
                userData: nil,
                imageBlurHashes: nil,
                backdropImageTags: nil,
                genres: ["Action", "Adventure", "Sci-Fi"],
                studios: nil,
                people: nil,
                providerIds: nil
            ),
            source: .library,
            viewModel: LibraryViewModel(appState: AppState())
        )
        .environmentObject(AppState())
        .environmentObject(NetworkMonitor(isConnected: false))
    }
}
