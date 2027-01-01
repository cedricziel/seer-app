import Combine
import NotificationClient
import PlaybackClient
import SeerCore
import SeerUI
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var notificationNavigation: NotificationNavigation
    /// Owned by the window, so each one keeps its own tab and opens its own links.
    @StateObject private var flowmarkRouter = FlowmarkURLRouter()
    @StateObject private var onboardingManager = OnboardingManager()
    @StateObject private var wifiMonitor = WiFiSSIDMonitor.shared
    @State private var resolvedContext: ServerURLResolver.Context?
    @State private var resolvedServerURL: URL?
    @State private var showPiPRestorePlayer = false
    @State private var checkedAuthentication: Bool?
    @State private var whatsNewPresentationActive = false
    @State private var pipPresentationActive = false

    private var resolutionContext: ServerURLResolver.Context? {
        guard let server = appState.activeServer else { return nil }
        return ServerURLResolver.shared.context(for: server)
    }

    var body: some View {
        Group {
            if appState.isAuthenticated {
                if let resolvedContext, let currentContext = resolutionContext,
                   resolvedContext.matchesConfiguration(of: currentContext) {
                    MainTabView(
                        // Every window sees the tap; one the user is not looking at must not take it.
                        notificationPresentationReady: scenePhase == .active && checkedAuthentication == true
                            && !onboardingManager.showWhatsNew && !whatsNewPresentationActive
                            && !showPiPRestorePlayer && !pipPresentationActive
                    )
                    .id(resolvedServerURL)
                    .environmentObject(onboardingManager)
                } else {
                    ProgressView("Connecting to server...")
                }
            } else {
                OnboardingFlowView(appState: appState, onboardingManager: onboardingManager)
                    .environmentObject(onboardingManager)
            }
        }
        .environmentObject(flowmarkRouter)
        .onOpenURL { url in
            flowmarkRouter.route(url)
        }
        .task(id: resolutionContext) {
            guard let server = appState.activeServer else { return }
            let context = resolutionContext
            guard let serverURL = await appState.resolveJellyfinURL(for: server.id), !Task.isCancelled,
                  context == resolutionContext else { return }
            resolvedServerURL = serverURL
            resolvedContext = context
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                wifiMonitor.refresh()
                // iCloud Keychain reports no changes, so check for synced logins here.
                appState.refreshAfterSync()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: AuthSessionEvent.expired)
                .receive(on: RunLoop.main)
        ) { notification in
            guard let fingerprint = AuthSessionEvent.credentialFingerprint(from: notification) else { return }
            appState.handleSessionExpired(
                scope: AuthSessionEvent.scope(from: notification),
                serverURL: AuthSessionEvent.serverURL(from: notification),
                credentialFingerprint: fingerprint
            )
        }
        .alert(
            "Session expired",
            isPresented: Binding(
                get: { appState.sessionExpiredMessage != nil },
                set: {
                    if !$0 {
                        appState.sessionExpiredMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(appState.sessionExpiredMessage ?? "")
        }
        .animation(.easeInOut, value: appState.isAuthenticated)
        .onChange(of: notificationNavigation.pendingDestination?.id, initial: true) { _, _ in
            guard let destination = notificationNavigation.pendingDestination,
                  appState.servers.contains(where: { $0.id == destination.serverID }),
                  appState.activeServerID != destination.serverID
            else { return }
            appState.switchServer(to: destination.serverID)
        }
        .playerCover(isPresented: $showPiPRestorePlayer, onDismiss: {
            pipPresentationActive = false
        }, content: {
            let pipManager = PiPPlaybackManager.shared
            if let item = pipManager.pipItem,
               let player = pipManager.pipPlayer {
                VideoPlayerView(
                    item: item,
                    appState: appState,
                    startPositionTicks: 0,
                    existingPlayer: player,
                    onPiPStart: { showPiPRestorePlayer = false }
                )
            } else {
                Color.clear.onAppear { showPiPRestorePlayer = false }
            }
        })
        .sheet(isPresented: $onboardingManager.showWhatsNew, onDismiss: {
            whatsNewPresentationActive = false
        }, content: {
            WhatsNewView(
                appName: "Flowmark",
                features: WhatsNewData.features,
                onContinue: {
                    onboardingManager.markWhatsNewSeen()
                }
            )
            .interactiveDismissDisabled()
            .presentationDetents([.large])
        })
        .onChange(of: PiPPlaybackManager.shared.shouldRestorePlayer) { _, shouldRestore in
            if shouldRestore {
                pipPresentationActive = true
                showPiPRestorePlayer = true
                PiPPlaybackManager.shared.clearRestoreRequest()
            }
        }
        .onChange(of: onboardingManager.showWhatsNew) { _, presented in
            if presented {
                whatsNewPresentationActive = true
            }
        }
        .onAppear {
            if appState.isAuthenticated {
                onboardingManager.checkAndShowWhatsNew()
            }
            checkedAuthentication = appState.isAuthenticated
        }
        .onChange(of: appState.isAuthenticated) { _, authenticated in
            checkedAuthentication = nil
            if authenticated {
                onboardingManager.checkAndShowWhatsNew()
            }
            checkedAuthentication = authenticated
        }
    }
}

struct MainTabView: View {
    let notificationPresentationReady: Bool
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var flowmarkRouter: FlowmarkURLRouter
    @EnvironmentObject private var notificationNavigation: NotificationNavigation
    @State private var showNotificationError = false
    @State private var notificationDestination: NotificationNavigation.Destination?

    var body: some View {
        TabView(selection: $flowmarkRouter.selectedTab) {
            Tab("Library", systemImage: "play.square.stack", value: .library) {
                LibraryView()
            }

            Tab("Discover", systemImage: "sparkles", value: .discover) {
                DiscoverView()
            }

            Tab("Search", systemImage: "magnifyingglass", value: .search, role: .search) {
                SearchView()
            }

            Tab("Downloads", systemImage: "arrow.down.circle", value: .downloads) {
                DownloadsView()
            }

            Tab("Requests", systemImage: "list.bullet.clipboard", value: .requests) {
                RequestsView()
            }
        }
        .task(id: notificationPresentationReady ? notificationNavigation.pendingDestination?.id : nil) {
            openNotificationDestination()
        }
        .sheet(item: $notificationDestination) { destination in
            NotificationDestinationView(destination: destination)
                .id(destination.id)
                .id(appState.serviceConfigurationID)
        }
        .alert("Notification unavailable", isPresented: $showNotificationError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The notification's server is no longer configured.")
        }
        #if os(iOS)
        .tabViewStyle(.sidebarAdaptable)
        #endif
        #if !os(tvOS)
        .background { tabShortcutButtons }
        #endif
    }

    #if !os(tvOS)
        /// Hardware-keyboard tab switching. Zero-sized and non-interactive:
        /// only the key equivalents are live.
        private var tabShortcutButtons: some View {
            ZStack {
                ForEach(Self.shortcutTabs.indices, id: \.self) { index in
                    Button("Tab \(index + 1)") {
                        flowmarkRouter.selectedTab = Self.shortcutTabs[index]
                    }
                    .keyboardShortcut(Self.shortcutKey(for: index), modifiers: .command)
                }

                Button("Search") {
                    flowmarkRouter.selectedTab = .search
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }

        /// Command-1 to Command-5, in the order the tabs are shown. iOS and macOS
        /// show the search-role tab last, wherever it is declared.
        static let shortcutTabs: [FlowmarkURLRouter.AppTab] = [
            .library, .discover, .downloads, .requests, .search
        ]

        private static func shortcutKey(for index: Int) -> KeyEquivalent {
            switch index {
            case 0: "1"
            case 1: "2"
            case 2: "3"
            case 3: "4"
            default: "5"
            }
        }
    #endif

    private func openNotificationDestination() {
        guard notificationPresentationReady, let pending = notificationNavigation.pendingDestination else { return }
        guard appState.servers.contains(where: { $0.id == pending.serverID }) else {
            notificationNavigation.clear()
            showNotificationError = true
            return
        }
        guard let destination = notificationNavigation.consume(
            if: notificationPresentationReady,
            activateServer: { serverID in
                if appState.activeServerID != serverID {
                    appState.switchServer(to: serverID)
                }
                return appState.activeServerID == serverID && appState.isAuthenticated
            }
        ) else { return }
        switch destination {
        case .request: flowmarkRouter.selectedTab = .requests
        case .download: flowmarkRouter.selectedTab = .downloads
        }
        notificationDestination = destination
    }
}

#Preview {
    ContentView()
        .environmentObject(AppState())
        .environmentObject(NotificationNavigation())
}
