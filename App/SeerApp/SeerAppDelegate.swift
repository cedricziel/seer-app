#if os(iOS)
    import BackgroundTasks
#endif
#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import DownloadClient
import NotificationClient
import SeerCore

/// App delegate for handling background URL session callbacks and background tasks
@MainActor
final class SeerAppDelegate: NSObject {
    let notificationNavigation = NotificationNavigation()

    /// Reference to the download manager (set by SeerApp)
    weak var downloadManager: DownloadManager?

    /// Reference to the notification manager (set by SeerApp)
    var notificationManager: NotificationManager?

    /// Owns the request status poller (set by SeerApp)
    var requestPolling: RequestPollingCoordinator?

    /// Background task identifier for request status polling
    static let requestPollTaskIdentifier = "com.cedricziel.seer.requestpoll"

    #if os(iOS)
        func application(
            _: UIApplication,
            didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            // Initialize TelemetryService for OpenTelemetry-based performance and crash diagnostics
            _ = TelemetryService.shared

            // Register background tasks
            registerBackgroundTasks()
            return true
        }

        // MARK: - Background URL Session Handling

        func application(
            _: UIApplication,
            handleEventsForBackgroundURLSession identifier: String,
            completionHandler: @escaping () -> Void
        ) {
            // Handle background URL session events for downloads
            if identifier == BackgroundSessionManager.sessionIdentifier {
                BackgroundSessionManager.shared.setBackgroundCompletionHandler(completionHandler)
            }
        }

        // MARK: - Background Task Registration

        private func registerBackgroundTasks() {
            // Launch handlers must run on the main queue. These closures are
            // formed inside a @MainActor type, so Swift 6 inserts a main-actor
            // isolation check into them. With `using: nil` BGTaskScheduler calls
            // them on a private background queue, that check traps, and the app
            // crashes whenever iOS launches one of these tasks in the background.
            // Register request status polling background task
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: Self.requestPollTaskIdentifier,
                using: .main
            ) { [weak self] task in
                self?.handleRequestPollTask(task)
            }
        }

        private func handleRequestPollTask(_ task: BGTask) {
            let run = runRequestPoll { task.setTaskCompleted(success: $0) }
            // The system calls the expiration handler on a queue of its choosing,
            // so it must stay nonisolated (see `registerBackgroundTasks`).
            task.expirationHandler = { @Sendable in
                run.expire()
            }
        }

        /// Schedules the next refresh, then polls. A background launch has no UI,
        /// so the poller comes from the coordinator rather than a view.
        func runRequestPoll(
            submit: (BGTaskRequest) throws -> Void = { try BGTaskScheduler.shared.submit($0) },
            complete: @escaping @MainActor (Bool) -> Void
        ) -> BackgroundRefreshRun {
            scheduleRequestPollTask(submit: submit)
            return BackgroundRefreshRun(
                operation: { [requestPolling] in await requestPolling?.pollOnce() ?? false },
                complete: complete
            )
        }

        /// Schedule the request status polling background task
        func scheduleRequestPollTask(
            submit: (BGTaskRequest) throws -> Void = { try BGTaskScheduler.shared.submit($0) }
        ) {
            guard requestPolling?.hasConfiguration == true else { return }
            // An app refresh task runs while the device is in use; a processing
            // task waits until it is idle.
            let request = BGAppRefreshTaskRequest(identifier: Self.requestPollTaskIdentifier)
            request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60) // 15 minutes

            do {
                try submit(request)
            } catch {
                print("Failed to schedule request poll task: \(error)")
            }
        } #endif
}

// MARK: - NotificationActionDelegate

extension SeerAppDelegate: NotificationActionDelegate {
    @MainActor
    func didTapNotification(category: NotificationCategory, info: NotificationInfo) {
        notificationNavigation.receive(category: category, info: info)
    }

    @MainActor
    func didTapRetryDownload(downloadID: UUID) {
        // Retry the failed download
        Task {
            do {
                try await downloadManager?.resumeDownload(downloadID)
            } catch {
                print("[SeerAppDelegate] Failed to retry download: \(error)")
            }
        }
    }

    @MainActor
    func didTapCancelDownload(downloadID: UUID) {
        // Cancel/delete the failed download
        Task {
            do {
                try await downloadManager?.cancelDownload(downloadID)
            } catch {
                print("[SeerAppDelegate] Failed to cancel download: \(error)")
            }
        }
    }
}

#if os(macOS)
    extension SeerAppDelegate: NSApplicationDelegate {
        func applicationDidFinishLaunching(_: Notification) {
            _ = TelemetryService.shared
        }
    }
#else
    extension SeerAppDelegate: UIApplicationDelegate {
        #if os(tvOS)
            func application(
                _: UIApplication,
                didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
            ) -> Bool {
                _ = TelemetryService.shared
                return true
            }
        #endif
    }
#endif
