import Foundation

/// What became of a change handed to delivery.
public enum NotificationDeliveryOutcome: Sendable {
    case delivered
    /// Turned off in preferences or denied in Settings. Not to be offered again.
    case suppressed
    /// Nothing reached the user. Offer the change again on the next poll.
    case deferred
}

/// Service that handles sending notifications for request status changes
@MainActor
public final class RequestNotificationService {
    private let notificationManager: NotificationManager
    private var isActive = true
    private let isSessionActive: @MainActor () -> Bool

    private var canNotify: Bool {
        isActive && !Task.isCancelled && isSessionActive()
    }

    /// Creates a service that rechecks live session state at each delivery boundary.
    public init(
        notificationManager: NotificationManager,
        isSessionActive: @escaping @MainActor () -> Bool = { true }
    ) {
        self.notificationManager = notificationManager
        self.isSessionActive = isSessionActive
    }

    /// Prevents an old session from notifying after logout or a server switch.
    public func retire() {
        isActive = false
    }

    // MARK: - Request Status Changed

    /// Send notification for request status change
    /// - Parameter resolveTitle: Called for a change without a title, only once it is about to be sent.
    @discardableResult
    public func notifyRequestStatusChanged(
        _ change: RequestStatusChange,
        serverID: String,
        resolveTitle: (@Sendable () async -> String?)? = nil
    ) async -> NotificationDeliveryOutcome {
        guard canNotify else { return .deferred }
        guard isEnabled(change) else { return .suppressed }

        // Request permission if needed
        let hasPermission = await notificationManager.requestPermissionIfNeeded(
            canRequestAuthorization: { [weak self] in self?.canNotify == true }
        )
        guard canNotify else { return .deferred }
        guard hasPermission else {
            let status = await notificationManager.refreshAuthorization()
            return status == .denied ? .suppressed : .deferred
        }

        var change = change
        if change.title == nil, let resolveTitle {
            change = await change.titled(resolveTitle())
        }

        // Schedule notification
        do {
            let scheduled = try await notificationManager.scheduleNotification(
                title: change.notificationTitle,
                body: change.notificationBody,
                category: .requestStatusChanged,
                userInfo: [
                    NotificationUserInfoKey.requestID.rawValue: change.requestID,
                    NotificationUserInfoKey.serverID.rawValue: serverID
                ],
                identifier: "request-status-\(serverID)-\(change.requestID)",
                canDeliver: { [weak self] in self?.canNotify == true }
            )
            return scheduled ? .delivered : .deferred
        } catch {
            print("[RequestNotificationService] Failed to schedule notification: \(error)")
            return .deferred
        }
    }

    /// Unset preferences mean enabled.
    private func isEnabled(_ change: RequestStatusChange) -> Bool {
        let preferences = notificationManager.preferences
        return switch change {
        case .approved: preferences?.requestApprovedEnabled != false
        case .available: preferences?.requestAvailableEnabled != false
        case .declined: preferences?.requestDeclinedEnabled != false
        }
    }
}
