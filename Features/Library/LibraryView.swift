import DownloadClient
import JellyfinClient
import OfflineSync
import PlaybackClient
import SeerCore
import SeerUI
import SwiftData
import SwiftUI

/// Main library browsing view
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var onboardingManager: OnboardingManager

    var body: some View {
        LibraryContentView(appState: appState, onboardingManager: onboardingManager)
            .id(appState.serviceConfigurationID)
    }
}

/// Internal view that creates the view model with the correct AppState
private struct LibraryContentView: View {
    @EnvironmentObject private var router: FlowmarkURLRouter
    @ObservedObject var appState: AppState
    @ObservedObject var onboardingManager: OnboardingManager
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var networkMonitor: NetworkMonitor
    @StateObject private var viewModel: LibraryViewModel
    @Environment(DownloadManager.self) private var downloadManager: DownloadManager?
    @State private var selectedItemForPlayback: MediaItem?
    @State private var path = NavigationPath()
    @State private var splitSelection: MediaItem?
    /// Bumped on every selection so re-opening the same title still resets the
    /// detail column's own navigation stack.
    @State private var selectionToken = 0
    #if !os(tvOS) && !os(macOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    #if os(tvOS)
        private let recentlyAddedCardWidth: CGFloat = 196
    #else
        private let recentlyAddedCardWidth: CGFloat = 140
    #endif

    /// Regular-width layouts get a content column plus a media detail column.
    /// tvOS always stays a single stack; native macOS always splits.
    private var usesSplitLayout: Bool {
        #if os(tvOS)
            false
        #elseif os(macOS)
            true
        #else
            horizontalSizeClass == .regular
        #endif
    }

    init(appState: AppState, onboardingManager: OnboardingManager) {
        self.appState = appState
        self.onboardingManager = onboardingManager
        _viewModel = StateObject(wrappedValue: LibraryViewModel(appState: appState))
    }

    var body: some View {
        rootContainer
            .task { await viewModel.loadHome(modelContext: modelContext, networkMonitor: networkMonitor) }
            .task(id: [router.pendingMedia?.id, appState.activeServerID]) {
                await router.consumePendingMedia(resolve: resolveRoute) { item in
                    path = NavigationPath()
                    showDetails(for: item)
                }
            }
            .onDisappear { viewModel.cancelAllTasks() }
            .onChange(of: usesSplitLayout) { _, isSplit in
                // A title open in the detail column must follow the layout:
                // push it when the window narrows, show it beside the content
                // when the window widens again.
                path = NavigationPath()
                if !isSplit, let item = splitSelection {
                    path.append(item)
                }
            }
            .onChange(of: appState.activeServerID) {
                path = NavigationPath()
                splitSelection = nil
                viewModel.serverChanged()
                Task { await viewModel.refresh() }
            }
            .playerCover(item: $selectedItemForPlayback) { item in
                VideoPlayerView(
                    item: item,
                    appState: appState,
                    startPositionTicks: item.userData?.playbackPositionTicks ?? 0,
                    onPiPStart: { selectedItemForPlayback = nil }
                )
            }
    }

    private func resolveRoute(_ route: FlowmarkURLRouter.MediaRoute) async -> MediaItem? {
        guard let targetServerID = route.serverID ?? appState.activeServerID,
              appState.configuration(for: targetServerID) != nil else { return nil }
        let serverID: UUID
        switch router.prepareMedia(route, activeServerID: appState.activeServerID) {
        case let .switchServer(target):
            appState.switchServer(to: target)
            return nil
        case let .load(target):
            serverID = target
        case nil:
            return nil
        }
        guard let credentials = await appState.resolvedJellyfinCredentials(for: serverID),
              !Task.isCancelled, appState.activeServerID == serverID else { return nil }
        let service = JellyfinService(
            serverURL: credentials.serverURL,
            accessToken: credentials.accessToken,
            userID: credentials.userId,
            deviceID: credentials.deviceId
        )
        let item = try? await service.getItem(id: route.itemID)
        guard !Task.isCancelled, appState.activeServerID == serverID else { return nil }
        return item
    }

    @ViewBuilder
    private var rootContainer: some View {
        #if os(tvOS)
            homeStack
        #else
            if usesSplitLayout {
                splitLayout
            } else {
                homeStack
            }
        #endif
    }

    #if !os(tvOS)
        /// Content column (home plus pushed grids) beside a media detail column.
        private var splitLayout: some View {
            NavigationSplitView {
                NavigationStack(path: $path) {
                    homeRoot
                }
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 520)
            } detail: {
                LibraryDetailColumn(
                    selectedItem: splitSelection,
                    selectionToken: selectionToken,
                    viewModel: viewModel
                )
            }
            .navigationSplitViewStyle(.balanced)
        }
    #endif

    private var homeStack: some View {
        NavigationStack(path: $path) {
            homeRoot
        }
    }

    /// Root screen of the home stack: loading/error switch, the toolbar,
    /// and the push destinations. Everything here is *inside* the
    /// `NavigationStack` so the toolbar items land in its navigation bar.
    private var homeRoot: some View {
        Group {
            if viewModel.isLoading, viewModel.libraries.isEmpty, viewModel.continueWatching.isEmpty {
                LoadingView(message: "Loading library...")
            } else if let error = hostAwareErrorMessage, viewModel.libraries.isEmpty {
                ErrorView(error: error) {
                    Task { await viewModel.refresh() }
                }
            } else {
                contentView
            }
        }
        .navigationTitle("Library")
        .toolbar { toolbarContent }
        .navigationDestination(for: MediaItem.self) { item in
            MediaDetailView(item: item, source: .library, viewModel: viewModel)
        }
        .navigationDestination(for: MediaItem.Person.self) { person in
            PersonDetailView(person: person, appState: appState)
        }
        .navigationDestination(for: LibraryGridDestination.self) { destination in
            LibraryGridView(
                destination: destination,
                appState: appState,
                selectedItem: usesSplitLayout ? splitSelectionBinding : nil
            )
        }
    }

    private var hostAwareErrorMessage: String? {
        guard let error = viewModel.errorMessage else { return nil }
        guard let host = appState.activeServer?.jellyfinHost else { return error }
        return "\(error) (\(host))"
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) { ServerSwitcherButton() }
        ToolbarItem(placement: .primaryAction) { SettingsButton() }
    }

    private var contentView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if viewModel.isShowingCachedData {
                    OfflineBanner(
                        isOffline: true,
                        lastSyncDate: viewModel.lastSyncDate,
                        onRefresh: { Task { await viewModel.refresh() } }
                    )
                    .accessibilityIdentifier("library.offlineBanner")
                }
                if onboardingManager.isFirstLaunchAfterSetup {
                    firstTimeTipSection
                }
                chipRow
                continueWatchingBlock
                recentlyAddedBlock
            }
            .padding(.vertical)
        }
        .refreshable { await viewModel.refresh() }
    }

    private var firstTimeTipSection: some View {
        VStack(spacing: 12) {
            OnboardingTipView(
                title: "Welcome to Your Library",
                description: "Your library is syncing. Explore the Discover tab to find new content while you wait."
            )
            .padding(.horizontal)

            Button {
                onboardingManager.clearFirstLaunchFlag()
            } label: {
                Text("Dismiss")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func openGrid(_ destination: LibraryGridDestination) {
        path.append(destination)
    }

    @ViewBuilder
    private var chipRow: some View {
        if !viewModel.libraries.isEmpty {
            LibraryChipRow(libraries: viewModel.libraries) { library in
                openGrid(.library(library))
            }
        }
    }

    // MARK: - Continue Watching

    @ViewBuilder
    private var continueWatchingBlock: some View {
        if viewModel.isLoadingContinueWatching {
            continueWatchingSkeleton
        } else if !viewModel.continueWatching.isEmpty {
            continueWatchingSection
        }
    }

    private var continueWatchingSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Watching").font(.title2).fontWeight(.bold).padding(.horizontal)
            #if !os(tvOS)
                SkeletonHeroRow().padding(.horizontal)
            #endif
            SkeletonLandscapeRow()
        }
    }

    private var continueWatchingSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Continue Watching").font(.title2).fontWeight(.bold).padding(.horizontal)
            #if os(tvOS)
                landscapeRow(items: Array(viewModel.continueWatching.prefix(4)))
            #else
                if let hero = viewModel.continueWatching.first {
                    heroCard(for: hero).padding(.horizontal)
                }
                let rest = Array(viewModel.continueWatching.dropFirst())
                if !rest.isEmpty {
                    landscapeRow(items: rest)
                }
            #endif
        }
    }

    private func landscapeRow(items: [MediaItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(items) { item in landscapeCard(for: item) }
            }
            .padding(.horizontal)
        }
    }

    private func heroCard(for item: MediaItem) -> some View {
        let downloaded = offlineDimmingEnabled && isItemDownloaded(item)
        // Offline, only downloaded items can play.
        let canPlay = !offlineDimmingEnabled || downloaded
        return ContinueWatchingHeroCard(
            caption: episodeCaption(for: item),
            title: item.name,
            subtitle: heroSubtitle(for: item),
            imageURL: continueWatchingImageURL(for: item),
            progress: progressFraction(for: item),
            isDownloaded: downloaded,
            showOfflineDimming: offlineDimmingEnabled,
            onResume: { selectedItemForPlayback = item },
            onShowDetails: { showDetails(for: item) },
            contextMenuConfig: contextMenuConfig(for: item, canPlay: canPlay, showDetails: true),
            contextMenuActions: contextMenuActions(for: item, canPlay: canPlay)
        )
    }

    private func landscapeCard(for item: MediaItem) -> some View {
        let downloaded = offlineDimmingEnabled && isItemDownloaded(item)
        // Offline, only downloaded items can play.
        let canPlay = !offlineDimmingEnabled || downloaded
        return ContinueWatchingLandscapeCard(
            title: item.name,
            subtitle: landscapeSubtitle(for: item),
            imageURL: continueWatchingImageURL(for: item),
            progress: progressFraction(for: item),
            isDownloaded: downloaded,
            showOfflineDimming: offlineDimmingEnabled,
            onResume: { selectedItemForPlayback = item },
            onShowDetails: { showDetails(for: item) },
            contextMenuConfig: contextMenuConfig(for: item, canPlay: canPlay, showDetails: true),
            contextMenuActions: contextMenuActions(for: item, canPlay: canPlay)
        )
    }

    private func continueWatchingImageURL(for item: MediaItem) -> URL? {
        if let backdropTags = item.backdropImageTags, !backdropTags.isEmpty {
            return viewModel.imageURL(for: item, type: .backdrop)
        }
        return viewModel.imageURL(for: item, type: .primary)
    }

    private func progressFraction(for item: MediaItem) -> Double? {
        if let percentage = item.playedPercentage {
            return percentage / 100.0
        }
        guard let positionTicks = item.userData?.playbackPositionTicks,
              let durationTicks = item.runTimeTicks, durationTicks > 0 else { return nil }
        return Double(positionTicks) / Double(durationTicks)
    }

    private func episodeCaption(for item: MediaItem) -> String? {
        guard item.type == .episode else { return nil }
        var parts: [String] = []
        if let seriesName = item.seriesName {
            parts.append(seriesName)
        }
        if let season = item.parentIndexNumber {
            parts.append("S\(season)")
        }
        if let episode = item.indexNumber {
            parts.append("E\(episode)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func heroSubtitle(for item: MediaItem) -> String? {
        item.remainingTimeText ?? item.seriesName ?? item.formattedRuntime
    }

    private func landscapeSubtitle(for item: MediaItem) -> String? {
        guard let remaining = item.remainingTimeText else {
            return item.seriesName ?? item.formattedRuntime
        }
        if let caption = episodeCaption(for: item) {
            return "\(caption) · \(remaining)"
        }
        return remaining
    }

    // MARK: - Recently Added

    @ViewBuilder
    private var recentlyAddedBlock: some View {
        if viewModel.isLoadingLatestItems {
            SkeletonCardRow(title: "Recently Added", cardCount: 5, cardWidth: recentlyAddedCardWidth)
        } else if !viewModel.latestItems.isEmpty {
            latestItemsSection
        } else if viewModel.hasLoadedLatestItems {
            recentlyAddedEmptySection
        }
    }

    private var latestItemsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            latestItemsHeader
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(viewModel.latestItems) { item in
                        latestItemCard(for: item)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var latestItemsHeader: some View {
        HStack {
            Text("Recently Added").font(.title2).fontWeight(.bold)
            Spacer()
            Button {
                openGrid(.recentlyAdded)
            } label: {
                Text("See All ›").font(.subheadline).foregroundStyle(Color.accentColor)
                #if !os(tvOS)
                    .contentShape(Rectangle().inset(by: -12))
                #endif
            }
            #if !os(tvOS)
            .buttonStyle(.plain)
            #endif
        }
        .padding(.horizontal)
    }

    private func latestItemCard(for item: MediaItem) -> some View {
        let downloaded = offlineDimmingEnabled ? isItemDownloaded(item) : false
        let text = RecentlyAddedCardText(item: item, isUnavailableOffline: offlineDimmingEnabled && !downloaded)
        let card = ZStack(alignment: .topTrailing) {
            MediaCard(
                title: text.title,
                subtitle: text.subtitle,
                imageURL: viewModel.imageURL(for: item)
            )
            .frame(width: recentlyAddedCardWidth)
            .opacity(offlineDimmingEnabled && !downloaded ? 0.5 : 1)
            if offlineDimmingEnabled, downloaded {
                downloadedBadge
            }
        }

        return Group {
            if usesSplitLayout {
                Button { selectInDetail(item) } label: { card }
                    .buttonStyle(.plain)
            } else {
                NavigationLink(value: item) { card }
                    .buttonStyle(.plain)
            }
        }
        .mediaContextMenu(
            config: contextMenuConfig(for: item, canPlay: item.isPlayable, showDetails: false),
            actions: contextMenuActions(for: item, canPlay: item.isPlayable)
        )
    }

    private var downloadedBadge: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.caption)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, .green)
            .padding(6)
    }

    private var recentlyAddedEmptySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recently Added").font(.title2).fontWeight(.bold).padding(.horizontal)
            SectionEmptyView(message: "No recent additions", systemImage: "film.stack")
        }
    }

    // MARK: - Download / Offline Helpers

    private var offlineDimmingEnabled: Bool {
        downloadManager != nil && viewModel.isShowingCachedData
    }

    private func isItemDownloaded(_ item: MediaItem) -> Bool {
        guard let downloadManager else { return false }
        return downloadManager.downloadSync(
            forItemID: item.id,
            serverID: appState.activeServerKey ?? "default"
        )?.state == .completed
    }

    // MARK: - Context Menu Helpers

    private func contextMenuConfig(for item: MediaItem, canPlay: Bool, showDetails: Bool) -> MediaContextMenuConfig {
        MediaContextMenuConfig(
            canPlay: canPlay,
            canDownload: false,
            isDownloaded: false,
            isWatched: item.userData?.played == true,
            showDetailsOption: showDetails
        )
    }

    private func contextMenuActions(for item: MediaItem, canPlay: Bool) -> MediaContextMenuActions {
        MediaContextMenuActions(
            onPlay: canPlay ? { selectedItemForPlayback = item } : nil,
            onToggleWatched: { watched in Task { try? await viewModel.markAsWatched(item, watched: watched) } },
            onShowDetails: { showDetails(for: item) }
        )
    }

    private func showDetails(for item: MediaItem) {
        if usesSplitLayout {
            selectInDetail(item)
        } else {
            splitSelection = item
            path.append(item)
        }
    }

    /// Selects a title in the detail column (or, when the window is compact,
    /// leaves it so the selection survives a rotation into regular width).
    private func selectInDetail(_ item: MediaItem) {
        splitSelection = item
        selectionToken += 1
    }

    private var splitSelectionBinding: Binding<MediaItem?> {
        Binding(
            get: { splitSelection },
            set: { newValue in
                splitSelection = newValue
                selectionToken += 1
            }
        )
    }
}

#Preview {
    LibraryView()
        .environmentObject(AppState())
        .environmentObject(NetworkMonitor(isConnected: false))
        .environmentObject(OnboardingManager())
        .environmentObject(FlowmarkURLRouter())
}
