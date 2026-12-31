#if os(iOS)
    import BackgroundTasks
#endif
import Foundation
import NotificationClient
import SeerCore
import SwiftData

protocol RequestStatusPolling: Sendable {
    func configure(serverURL: URL, apiKey: String, jellyfinUserID: String?) async
    func startPolling() async
    func retire() async
    func poll() async -> Bool
}

extension RequestStatusPoller: RequestStatusPolling {}

/// What a request poller is built from. The Jellyfin address is deliberately
/// absent: it flips between internal and external with the network.
struct RequestPollingConfiguration: Equatable {
    let serverKey: String
    let serverURL: URL
    let apiKey: String
    /// Whose requests count as own, so another user signing in replaces the poller.
    let jellyfinUserID: String?
}

@MainActor
extension RequestPollingConfiguration {
    init?(appState: AppState) {
        guard appState.isAuthenticated, let serverKey = appState.activeServerKey,
              let serverURL = appState.jellyseerrServerURL, let apiKey = appState.jellyseerrAPIKey
        else { return nil }
        self.init(
            serverKey: serverKey, serverURL: serverURL, apiKey: apiKey,
            jellyfinUserID: appState.jellyfinUserID
        )
    }
}

/// Owns the request status poller, so that the UI and a background launch without
/// one work with the same instance.
@MainActor
final class RequestPollingCoordinator {
    typealias MakePoller = (RequestPollingConfiguration) -> (
        poller: any RequestStatusPolling,
        retireNotifications: () -> Void
    )

    private struct Session {
        let configuration: RequestPollingConfiguration
        let poller: any RequestStatusPolling
        let retireNotifications: () -> Void
        let configured: Task<Void, Never>
    }

    private let configuration: () -> RequestPollingConfiguration?
    private let makePoller: MakePoller
    private let cancelBackgroundRefresh: () -> Void
    private var session: Session?

    init(
        configuration: @escaping () -> RequestPollingConfiguration?,
        makePoller: @escaping MakePoller,
        cancelBackgroundRefresh: @escaping () -> Void
    ) {
        self.configuration = configuration
        self.makePoller = makePoller
        self.cancelBackgroundRefresh = cancelBackgroundRefresh
    }

    var hasConfiguration: Bool {
        configuration() != nil
    }

    /// Polls the current configuration for as long as the app runs. Call after
    /// anything that may have changed it; an unchanged one keeps its poller.
    func startPolling() {
        guard let session = currentSession() else { return }
        Task {
            await session.configured.value
            await session.poller.startPolling()
        }
    }

    /// One poll for a background refresh, without starting the repeating one.
    func pollOnce() async -> Bool {
        guard let session = currentSession() else { return false }
        await session.configured.value
        return await session.poller.poll()
    }

    /// Retires and replaces the session if the configuration changed since the last call.
    private func currentSession() -> Session? {
        let latest = configuration()
        if let session, session.configuration == latest {
            return session
        }

        if let replaced = session {
            replaced.retireNotifications()
            Task { await replaced.poller.retire() }
        }
        session = latest.map { latest in
            let (poller, retireNotifications) = makePoller(latest)
            return Session(
                configuration: latest,
                poller: poller,
                retireNotifications: retireNotifications,
                configured: Task {
                    await poller.configure(
                        serverURL: latest.serverURL, apiKey: latest.apiKey, jellyfinUserID: latest.jellyfinUserID
                    )
                }
            )
        }
        if latest == nil {
            cancelBackgroundRefresh()
        }
        return session
    }
}

extension RequestPollingCoordinator {
    convenience init(
        appState: AppState,
        notificationManager: NotificationManager,
        modelContainer: ModelContainer
    ) {
        self.init(
            configuration: { RequestPollingConfiguration(appState: appState) },
            makePoller: { configuration in
                let service = RequestNotificationService(notificationManager: notificationManager) {
                    appState.isAuthenticated && appState.activeServerKey == configuration.serverKey
                }
                let poller = RequestStatusPoller(
                    modelContainer: modelContainer,
                    notificationService: service,
                    serverID: configuration.serverKey
                )
                return (poller, { service.retire() })
            },
            cancelBackgroundRefresh: {
                #if os(iOS)
                    BGTaskScheduler.shared.cancel(
                        taskRequestWithIdentifier: SeerAppDelegate.requestPollTaskIdentifier
                    )
                #endif
            }
        )
    }
}
