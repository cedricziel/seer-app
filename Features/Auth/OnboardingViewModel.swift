import Combine
import Foundation
import JellyfinClient
import SeerCore
import SeerUI
import SwiftUI

/// View model for the first-run onboarding flow. Coordinates Bonjour
/// discovery, Quick Connect, manual URL entry, and password fallback.
@MainActor
final class OnboardingViewModel: ObservableObject {
    enum Phase: Equatable {
        case welcome
        case manualEntry
        case quickConnect(serverDisplay: String)
        case password(serverDisplay: String)
        case completing
    }

    struct SelectedServer: Equatable {
        let displayName: String
        let url: URL
        let discoveredViaBonjour: Bool
        var configurationID: UUID?
    }

    // MARK: - Welcome state

    @Published private(set) var phase: Phase = .welcome

    // MARK: - Manual entry

    @Published var manualURL: String = ""
    @Published private(set) var isValidatingManualURL: Bool = false
    @Published private(set) var manualURLError: String?

    // MARK: - Quick Connect

    @Published private(set) var quickConnectCode: String?
    @Published private(set) var quickConnectIsPolling: Bool = false
    @Published private(set) var quickConnectError: String?

    // MARK: - Password

    @Published var passwordUsername: String = ""
    @Published var passwordPassword: String = ""
    @Published private(set) var isAuthenticating: Bool = false
    @Published private(set) var passwordError: String?

    /// Set when credentials could not be stored after a successful sign-in.
    @Published var completionError: String?

    // MARK: - Dependencies

    typealias QuickConnectTransportFactory = @MainActor (URL) -> any QuickConnectTransport

    struct PasswordAuthResult {
        let response: AuthResponse
        let deviceID: String
    }

    typealias PasswordAuthenticator = @MainActor (URL, String, String) async throws -> PasswordAuthResult

    private let appState: AppState
    private let onboardingManager: OnboardingManager
    let bonjour: BonjourDiscovery
    private let serverInfoFetcher: ServerInfoFetcher
    private let resolver: WelcomeStateResolver
    private let quickConnectTransportFactory: QuickConnectTransportFactory
    private let quickConnectTimeout: Duration
    private let passwordAuthenticator: PasswordAuthenticator

    private(set) var selectedServer: SelectedServer?
    /// Changes whenever the user picks a server or leaves the current one, so
    /// responses for an earlier choice can be discarded.
    private var selectionID = UUID()
    private var selectionTask: Task<Void, Never>?
    private var quickConnectSession: QuickConnectSession?
    private var quickConnectStateObservation: AnyCancellable?
    private var discoveryObservation: AnyCancellable?

    // MARK: - Init

    init(
        appState: AppState,
        onboardingManager: OnboardingManager,
        bonjour: BonjourDiscovery? = nil,
        serverInfoFetcher: ServerInfoFetcher = ServerInfoFetcher(),
        quickConnectTransportFactory: QuickConnectTransportFactory? = nil,
        passwordAuthenticator: PasswordAuthenticator? = nil,
        quickConnectTimeout: Duration = .seconds(600)
    ) {
        self.quickConnectTimeout = quickConnectTimeout
        self.appState = appState
        self.onboardingManager = onboardingManager
        self.bonjour = bonjour ?? BonjourDiscovery()
        self.serverInfoFetcher = serverInfoFetcher
        self.quickConnectTransportFactory = quickConnectTransportFactory
            ?? Self.defaultQuickConnectTransportFactory
        self.passwordAuthenticator = passwordAuthenticator
            ?? Self.defaultPasswordAuthenticator
        resolver = WelcomeStateResolver()
        // `welcomeSuggestions` reads the discovery object, which SwiftUI does
        // not observe through this view model.
        discoveryObservation = self.bonjour.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
        }
    }

    @MainActor
    private static func defaultQuickConnectTransportFactory(_: URL) -> any QuickConnectTransport {
        URLSessionQuickConnectTransport(deviceID: ClientIdentity.deviceID)
    }

    @MainActor
    private static func defaultPasswordAuthenticator(
        url: URL,
        username: String,
        password: String
    ) async throws -> PasswordAuthResult {
        let service = JellyfinService(serverURL: url)
        let response = try await service.authenticate(username: username, password: password)
        let deviceID = await service.getDeviceID()
        return PasswordAuthResult(response: response, deviceID: deviceID)
    }

    func start() {
        bonjour.start()
        TelemetryService.shared.recordOnboardingWelcomeShown()
    }

    func stop() {
        bonjour.stop()
        beginSelection()
    }

    /// Abandons work for the previous choice and returns the new choice's ID.
    @discardableResult
    private func beginSelection() -> UUID {
        selectionTask?.cancel()
        selectionTask = nil
        clearQuickConnect()
        isValidatingManualURL = false
        isAuthenticating = false
        selectionID = UUID()
        return selectionID
    }

    private func select(_ server: SelectedServer) {
        let selection = beginSelection()
        selectedServer = server
        selectionTask = Task { await advanceToAuth(selection: selection) }
    }

    // MARK: - Welcome

    /// Maps current `appState.servers` + Bonjour discoveries through the
    /// resolver and returns the data the `WelcomeView` needs.
    var welcomeSuggestions: (primary: WelcomeView.Suggestion?, secondary: [WelcomeView.Suggestion]) {
        let synced = appState.servers.map { config in
            WelcomeSuggestion(
                id: "synced-\(config.id.uuidString)",
                title: config.name,
                subtitle: isSignedIn(config) ? "Signed in" : "Sign back in",
                source: .synced,
                symbolName: "icloud.fill"
            )
        }
        let discovered = bonjour.discoveredServers.map { server in
            WelcomeSuggestion(
                id: "bonjour-\(server.id)",
                title: server.name,
                subtitle: "\(server.host) · on this Wi-Fi",
                source: .bonjour,
                symbolName: "wifi"
            )
        }
        let state = resolver.resolve(synced: synced, bonjour: discovered)
        let primary: WelcomeView.Suggestion? = switch state.primary {
        case .manualEntry: nil
        case let .suggestion(suggestion): Self.toViewSuggestion(suggestion)
        }
        return (primary, state.secondary.map(Self.toViewSuggestion))
    }

    func selectSuggestion(_ viewSuggestion: WelcomeView.Suggestion) {
        // Map the view's id back to an actual server (synced config or
        // discovered host) and advance to the auth phase.
        if viewSuggestion.id.hasPrefix("bonjour-") {
            let bonjourID = String(viewSuggestion.id.dropFirst("bonjour-".count))
            guard let discovered = bonjour.discoveredServers.first(where: { $0.id == bonjourID })
            else { return }
            TelemetryService.shared.recordOnboardingPathSelected(.bonjour)
            select(SelectedServer(
                displayName: discovered.name,
                url: discovered.url,
                discoveredViaBonjour: true
            ))
        } else if viewSuggestion.id.hasPrefix("synced-") {
            let uuidString = String(viewSuggestion.id.dropFirst("synced-".count))
            guard let uuid = UUID(uuidString: uuidString),
                  let config = appState.servers.first(where: { $0.id == uuid })
            else { return }
            TelemetryService.shared.recordOnboardingPathSelected(.icloud)
            if isSignedIn(config) {
                returnToSignedInServer(config)
                return
            }
            select(SelectedServer(
                displayName: config.name,
                url: config.jellyfinURL,
                discoveredViaBonjour: false,
                configurationID: config.id
            ))
        }
    }

    private func isSignedIn(_ config: ServerConfiguration) -> Bool {
        appState.jellyfinCredentials(for: config.id) != nil
    }

    private func returnToSignedInServer(_ config: ServerConfiguration) {
        beginSelection()
        appState.switchServer(to: config.id)
        onboardingManager.markOnboardingComplete()
        TelemetryService.shared.recordOnboardingCompleted()
    }

    func tapManualEntry() {
        beginSelection()
        phase = .manualEntry
        manualURLError = nil
        TelemetryService.shared.recordOnboardingPathSelected(.manual)
    }

    // MARK: - Manual entry

    func validateManualURLAndAdvance() async {
        guard !isValidatingManualURL else { return }
        let trimmed = manualURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.host != nil
        else {
            manualURLError = "Please enter a valid URL (https://...)."
            return
        }

        let selection = beginSelection()
        isValidatingManualURL = true
        manualURLError = nil
        defer {
            if selection == selectionID {
                isValidatingManualURL = false
            }
        }

        do {
            let info = try await serverInfoFetcher.fetch(from: parsed)
            guard selection == selectionID else { return }
            selectedServer = SelectedServer(
                displayName: info.serverName ?? parsed.host ?? "Server",
                url: parsed,
                discoveredViaBonjour: false
            )
            await advanceToAuth(selection: selection)
        } catch let error as ServerInfoFetcher.ServerInfoError {
            guard selection == selectionID else { return }
            manualURLError = error.errorDescription
        } catch {
            guard selection == selectionID else { return }
            manualURLError = error.localizedDescription
        }
    }

    // MARK: - Auth phase entry

    /// Probes Quick Connect availability and routes to the appropriate auth
    /// phase. If the server has Quick Connect enabled, initiates the session
    /// and goes to `.quickConnect`. Otherwise falls back to `.password`.
    private func advanceToAuth(selection: UUID) async {
        guard selection == selectionID, let selected = selectedServer else { return }
        let transport = quickConnectTransportFactory(selected.url)
        let isEnabled = await (try? transport.isEnabled(serverURL: selected.url)) ?? false
        guard selection == selectionID else { return }
        if isEnabled {
            await beginQuickConnect(server: selected, transport: transport)
        } else {
            phase = .password(serverDisplay: selected.displayName)
            passwordError = nil
            passwordUsername = ""
            passwordPassword = ""
        }
    }

    func switchToQuickConnect() async {
        guard let selected = selectedServer else { return }
        let transport = quickConnectTransportFactory(selected.url)
        await beginQuickConnect(server: selected, transport: transport)
    }

    private func beginQuickConnect(server: SelectedServer, transport: any QuickConnectTransport) async {
        clearQuickConnect()
        let session = QuickConnectSession(
            serverURL: server.url, transport: transport, timeout: quickConnectTimeout
        )
        quickConnectSession = session
        quickConnectIsPolling = true
        phase = .quickConnect(serverDisplay: server.displayName)
        observeQuickConnect(session)
        TelemetryService.shared.recordOnboardingAuthMethod(.quickConnect)
        await session.start()
        if quickConnectSession !== session {
            session.cancel()
        }
    }

    private func clearQuickConnect() {
        quickConnectStateObservation = nil
        quickConnectSession?.cancel()
        quickConnectSession = nil
        quickConnectCode = nil
        quickConnectError = nil
        quickConnectIsPolling = false
    }

    func switchToPassword() {
        clearQuickConnect()
        guard let selected = selectedServer else { return }
        phase = .password(serverDisplay: selected.displayName)
    }

    func cancelQuickConnect() {
        beginSelection()
        phase = .welcome
    }

    func backToWelcome() {
        beginSelection()
        phase = .welcome
        manualURLError = nil
        passwordError = nil
    }

    // MARK: - Password authentication

    func submitPassword() async {
        guard let selected = selectedServer else { return }
        guard !passwordUsername.isEmpty else {
            passwordError = "Please enter your username."
            return
        }

        let selection = selectionID
        isAuthenticating = true
        passwordError = nil
        defer {
            if selection == selectionID {
                isAuthenticating = false
            }
        }

        do {
            let result = try await passwordAuthenticator(
                selected.url,
                passwordUsername,
                passwordPassword
            )
            guard selection == selectionID else { return }
            TelemetryService.shared.recordOnboardingAuthMethod(.password)
            await persistAndComplete(
                accessToken: result.response.accessToken,
                userID: result.response.user.id,
                deviceID: result.deviceID,
                selected: selected
            )
        } catch let error as JellyfinService.JellyfinError {
            guard selection == selectionID else { return }
            switch error {
            case .invalidCredentials:
                passwordError = "Invalid username or password."
            default:
                passwordError = error.errorDescription
            }
        } catch {
            guard selection == selectionID else { return }
            passwordError = error.localizedDescription
        }
    }

    // MARK: - Quick Connect observation

    private func observeQuickConnect(_ session: QuickConnectSession) {
        quickConnectStateObservation = session.$state.sink { [weak self, weak session] state in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session, quickConnectSession === session else { return }
                handleQuickConnect(state: state, session: session)
            }
        }
    }

    private func handleQuickConnect(state: QuickConnectSession.State, session: QuickConnectSession) {
        switch state {
        case .idle:
            break
        case let .pending(code, _):
            quickConnectCode = code
            quickConnectError = nil
            quickConnectIsPolling = true
        case let .approved(authResponse):
            quickConnectIsPolling = false
            Task {
                guard quickConnectSession === session else { return }
                await finishQuickConnectAuth(authResponse: authResponse, session: session)
            }
        case .expired:
            quickConnectCode = nil
            quickConnectIsPolling = false
            quickConnectError = "Code expired. Request a new code to try again."
        case let .failed(error):
            quickConnectCode = nil
            quickConnectIsPolling = false
            quickConnectError = error.errorDescription
        case .cancelled:
            quickConnectIsPolling = false
        }
    }

    private func finishQuickConnectAuth(authResponse: AuthResponse, session: QuickConnectSession) async {
        guard let selected = selectedServer else { return }
        let service = JellyfinService(
            serverURL: selected.url,
            accessToken: authResponse.accessToken,
            userID: authResponse.user.id
        )
        let deviceID = await service.getDeviceID()
        guard quickConnectSession === session else { return }
        await persistAndComplete(
            accessToken: authResponse.accessToken,
            userID: authResponse.user.id,
            deviceID: deviceID,
            selected: selected
        )
    }

    // MARK: - Completion

    private func persistAndComplete(
        accessToken: String,
        userID: String,
        deviceID: String,
        selected: SelectedServer
    ) async {
        let previousPhase = phase
        phase = .completing

        let config: ServerConfiguration
        let isNewConfiguration: Bool
        if let configurationID = selected.configurationID,
           let existing = appState.configuration(for: configurationID) {
            config = existing
            isNewConfiguration = false
        } else {
            let internalURL = if selected.discoveredViaBonjour {
                selected.url
            } else {
                await fetchLocalAddress(from: selected.url)
            }
            config = ServerConfiguration(
                name: selected.displayName,
                jellyfinURL: selected.url,
                jellyfinUserID: userID,
                lastUsed: Date(),
                createdAt: Date(),
                internalJellyfinURL: internalURL == selected.url ? nil : internalURL,
                internalNetworkSSIDs: []
            )
            appState.addServer(config)
            isNewConfiguration = true
        }

        let credentialsSaved = appState.saveJellyfinCredentials(
            serverID: config.id,
            accessToken: accessToken,
            userID: userID,
            deviceID: deviceID
        )

        guard credentialsSaved else {
            // Do not leave a half-configured server behind, and do not flip
            // `isAuthenticated`: the session would have no credentials.
            if isNewConfiguration {
                appState.deleteServer(config)
            }
            completionError = "Couldn't save your credentials on this device. Try signing in again."
            phase = previousPhase
            return
        }

        appState.switchServer(to: config.id)
        onboardingManager.markOnboardingComplete()
        appState.isAuthenticated = true
        TelemetryService.shared.recordOnboardingCompleted()
    }

    private func fetchLocalAddress(from baseURL: URL) async -> URL? {
        do {
            let info = try await serverInfoFetcher.fetch(from: baseURL)
            guard let local = info.localAddress, local != baseURL else { return nil }
            return local
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private static func toViewSuggestion(_ suggestion: WelcomeSuggestion) -> WelcomeView.Suggestion {
        WelcomeView.Suggestion(
            id: suggestion.id,
            title: suggestion.title,
            subtitle: suggestion.subtitle,
            symbolName: suggestion.symbolName
        )
    }
}

private enum ClientIdentity {
    static var deviceID: String {
        if let stored = KeychainManager.shared.getString(for: .jellyfinDeviceID) {
            return stored
        }
        let new = UUID().uuidString
        KeychainManager.shared.save(new, for: .jellyfinDeviceID)
        return new
    }
}
