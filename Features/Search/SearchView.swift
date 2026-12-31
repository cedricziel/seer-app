import JellyseerrClient
import SeerCore
import SeerUI
import SwiftUI

extension SearchViewModel: RequestFlowProvider {}

struct SearchView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        SearchScopeView(appState: appState)
            .id(LibrarySearchSession(appState: appState))
    }
}

private struct LibrarySearchSession: Hashable {
    let serverID: UUID?
    let serverURL: URL?
    let userID: String?
    let accessToken: String?
    let deviceID: String?

    @MainActor
    init(appState: AppState) {
        serverID = appState.activeServerID
        serverURL = appState.jellyfinServerURL
        userID = appState.jellyfinUserID
        accessToken = appState.jellyfinAccessToken
        deviceID = appState.jellyfinDeviceID
    }
}

private struct SearchScopeView: View {
    @ObservedObject var appState: AppState
    @State private var scope: Scope = .library
    @State private var query = ""

    private enum Scope: String, CaseIterable {
        case library = "Library"
        case catalog = "Catalog"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Search scope", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .padding()

                switch scope {
                case .library: LibrarySearchView(appState: appState, query: $query)
                case .catalog: SearchContentView(appState: appState, query: $query)
                }
            }
            .navigationTitle("Search")
            .toolbar {
                ToolbarItem(placement: .navigation) { ServerSwitcherButton() }
                ToolbarItem(placement: .primaryAction) { SettingsButton() }
            }
        }
    }
}

/// Internal view that creates the view model with the correct AppState
private struct SearchContentView: View {
    @ObservedObject var appState: AppState
    @StateObject private var viewModel: SearchViewModel
    #if os(macOS)
        private let horizontalSizeClass: MediaSizeClass? = .regular
    #else
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @Binding var query: String

    @StateObject private var requests = RequestFlow()

    // Pending Request action waiting for Jellyseerr connect
    @State private var pendingRequestAfterConnect: SearchResult?
    @State private var showJellyseerrConnectSheet: Bool = false

    init(appState: AppState, query: Binding<String>) {
        self.appState = appState
        _query = query
        _viewModel = StateObject(wrappedValue: SearchViewModel(appState: appState))
    }

    var body: some View {
        Group {
            if !viewModel.isJellyseerrConfigured {
                notConfiguredView
            } else {
                searchContentView
            }
        }
        .searchable(text: $query, prompt: "Search catalog to request")
        .task(id: query) {
            viewModel.searchQuery = query
            await viewModel.search()
        }
        .requestFlow(requests, provider: viewModel)
        .sheet(isPresented: $showJellyseerrConnectSheet) {
            JellyseerrConnectSheet(
                connector: connectJellyseerr,
                onSuccess: {
                    showJellyseerrConnectSheet = false
                    // Resume the originating Request tap once Jellyseerr
                    // is configured. Defer to the next runloop so the
                    // sheet's dismiss animation completes first.
                    if let pending = pendingRequestAfterConnect {
                        pendingRequestAfterConnect = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(50))
                            handleRequestAction(pending)
                        }
                    }
                },
                onCancel: {
                    showJellyseerrConnectSheet = false
                    pendingRequestAfterConnect = nil
                }
            )
        }
        .onChange(of: appState.serviceConfigurationID) {
            viewModel.serverChanged()
        }
    }

    // MARK: - Not Configured View

    private var notConfiguredView: some View {
        JellyseerrConnectPrompt(
            title: "Search Movies & Shows",
            description: "Connect Jellyseerr to search and request new titles.",
            onSuccess: {
                viewModel.serverChanged()
                viewModel.searchQuery = query
                Task { await viewModel.search() }
            }
        )
    }

    // MARK: - Search Content

    @ViewBuilder
    private var searchContentView: some View {
        if viewModel.isDebouncing, viewModel.searchResults.isEmpty {
            VStack {
                searchProgressBanner
                Spacer()
            }
        } else if viewModel.isSearching, viewModel.searchResults.isEmpty {
            LoadingView(message: "Searching...")
        } else if let error = viewModel.errorMessage {
            ErrorView(error: error) {
                Task {
                    await viewModel.search()
                }
            }
        } else if viewModel.hasSearched, viewModel.searchResults.isEmpty {
            EmptyContentView(
                title: "No Results",
                systemImage: "magnifyingglass",
                description: "Try searching for something else"
            )
        } else if !viewModel.hasSearched {
            searchEmptyState
        } else {
            VStack(spacing: 0) {
                searchProgressBanner
                searchResultsGrid
            }
        }
    }

    @ViewBuilder
    private var searchEmptyState: some View {
        if viewModel.recentQueries.isEmpty {
            EmptyContentView(
                title: "Search Catalog",
                systemImage: "magnifyingglass",
                description: "Search for movies and TV shows to request"
            )
        } else {
            recentQueriesList
        }
    }

    private var recentQueriesList: some View {
        List {
            Section {
                ForEach(viewModel.recentQueries, id: \.self) { query in
                    Button {
                        self.query = query
                    } label: {
                        HStack {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(query)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel("Search again for \(query)")
                    #if os(tvOS)
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.removeRecentQuery(query)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    #else
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                viewModel.removeRecentQuery(query)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    #endif
                }
            } header: {
                HStack {
                    Text("Recent Searches")
                    Spacer()
                    Button("Clear") {
                        viewModel.clearRecentQueries()
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("search.clearRecents")
                }
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("search.recentQueries")
    }

    @ViewBuilder
    private var searchProgressBanner: some View {
        if viewModel.isDebouncing || viewModel.isSearching {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.mini)
                Text(viewModel.isDebouncing ? "Searching..." : "Loading more results...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .accessibilityIdentifier("search.progressBanner")
        }
    }

    // MARK: - Search Results Grid

    private var searchResultsGrid: some View {
        ScrollView {
            LazyVGrid(columns: mediaGridColumns(horizontalSizeClass: horizontalSizeClass), spacing: 16) {
                ForEach(viewModel.searchResults) { result in
                    SearchResultCard(
                        result: result,
                        canRequest4K: viewModel.canRequest4K(result),
                        onViewDetails: { requests.detail = result },
                        onRequest: { handleRequestAction(result) }
                    )
                    .onTapGesture {
                        requests.detail = result
                    }
                    .onAppear {
                        if result == viewModel.searchResults.last {
                            Task {
                                await viewModel.loadMoreResults()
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

    // MARK: - Actions

    @MainActor
    @Sendable
    private func connectJellyseerr(url: URL, apiKey: String) async throws {
        let configurationID = appState.serviceConfigurationID
        let service = JellyseerrService(serverURL: url, apiKey: apiKey)
        let userInfo = try await service.verifyAuth()
        guard configurationID == appState.serviceConfigurationID else { throw CancellationError() }
        appState.saveJellyseerrCredentials(serverURL: url, apiKey: apiKey, permissions: userInfo.permissions)
    }

    private func handleRequestAction(_ result: SearchResult) {
        // Defensive: if Jellyseerr is unconfigured (e.g. server switch
        // mid-flow), present the connect sheet and resume on success.
        guard viewModel.isJellyseerrConfigured else {
            pendingRequestAfterConnect = result
            showJellyseerrConnectSheet = true
            return
        }

        requests.request(result, using: viewModel)
    }
}

#Preview {
    SearchView()
        .environmentObject(AppState())
}
