import JellyseerrClient
import NotificationClient
import SwiftUI

/// What a results screen needs to request media
@MainActor
protocol RequestFlowProvider: RequestOptionsProvider {
    var userPermissions: UserPermissions { get }
    func clearTVDetails()
    func requestMedia(_ result: SearchResult) async throws
    func requestMediaWithOptions(_ result: SearchResult, seasons: [Int]?, is4k: Bool) async throws
}

extension RequestFlowProvider {
    /// 4K permission is granted separately for movies and shows.
    func canRequest4K(_ result: SearchResult) -> Bool {
        result.mediaType == .tvShow ? userPermissions.canRequest4KTV : userPermissions.canRequest4KMovie
    }
}

/// State of the detail sheet, options sheet and alerts on a screen that lists results
@MainActor
final class RequestFlow: ObservableObject {
    @Published var detail: SearchResult?
    /// Options opened from the list
    @Published var options: SearchResult?
    /// Options opened from the detail sheet. The screen is already showing a sheet then,
    /// so the detail sheet has to present them.
    @Published var detailOptions: SearchResult?
    @Published var errorMessage: String?
    @Published var showSuccess = false
    @Published private(set) var isRequesting = false
    /// SwiftUI drops an alert raised while two stacked sheets close, so success is
    /// reported once the detail sheet is gone.
    private var reportsSuccessOnDismiss = false

    /// Shows the options for a show or a possible 4K request, and otherwise requests at once.
    func request(_ result: SearchResult, using provider: some RequestFlowProvider) {
        let isTV = result.mediaType == .tvShow
        guard isTV || (provider.canRequest4K(result) && result.isRequestable(is4k: true)) else {
            Task { await perform { try await provider.requestMedia(result) } }
            return
        }
        if isTV {
            provider.clearTVDetails()
            Task { await provider.loadTVDetails(tmdbId: result.id) }
        }
        if detail == nil {
            options = result
        } else {
            detailOptions = result
        }
    }

    func submit(
        _ result: SearchResult, seasons: [Int]?, is4k: Bool, using provider: some RequestFlowProvider
    ) async {
        options = nil
        detailOptions = nil
        await perform { try await provider.requestMediaWithOptions(result, seasons: seasons, is4k: is4k) }
        provider.clearTVDetails()
    }

    func detailDismissed() {
        guard reportsSuccessOnDismiss else { return }
        reportsSuccessOnDismiss = false
        showSuccess = true
    }

    private func perform(_ operation: () async throws -> Void) async {
        isRequesting = true
        do {
            try await operation()
            if detail == nil {
                showSuccess = true
            } else {
                reportsSuccessOnDismiss = true
                detail = nil
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRequesting = false
    }
}

extension View {
    func requestFlow(_ flow: RequestFlow, provider: some RequestFlowProvider) -> some View {
        modifier(RequestFlowPresentation(flow: flow, provider: provider))
    }

    fileprivate func requestFailedAlert(_ flow: RequestFlow, isActive: Bool) -> some View {
        alert("Request Failed", isPresented: .init(
            get: { isActive && flow.errorMessage != nil },
            set: {
                if !$0 {
                    flow.errorMessage = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(flow.errorMessage ?? "An error occurred")
        }
    }
}

private struct RequestFlowPresentation<Provider: RequestFlowProvider>: ViewModifier {
    @ObservedObject var flow: RequestFlow
    @ObservedObject var provider: Provider
    @Environment(NotificationManager.self) private var notificationManager: NotificationManager?

    func body(content: Content) -> some View {
        content
            .onChange(of: flow.showSuccess) { _, isShown in
                if isShown {
                    notificationManager?.promptForPermission()
                }
            }
            .alert("Request Submitted", isPresented: $flow.showSuccess) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Your request has been submitted successfully.")
            }
            .requestFailedAlert(flow, isActive: flow.detail == nil)
            .sheet(item: $flow.detail, onDismiss: flow.detailDismissed) { result in
                SearchResultDetailSheet(
                    result: result,
                    canRequest4K: provider.canRequest4K(result),
                    tvDetails: provider.tvDetails?.id == result.id ? provider.tvDetails : nil,
                    onRequest: { flow.request(result, using: provider) },
                    isRequesting: flow.isRequesting
                )
                .task {
                    // A tracked show may have no season left to request.
                    if result.mediaType == .tvShow, result.mediaInfo != nil {
                        await provider.loadTVDetails(tmdbId: result.id)
                    }
                }
                .presentationDetents([.medium, .large])
                .sheet(item: $flow.detailOptions) { optionsSheet(for: $0) }
                .requestFailedAlert(flow, isActive: true)
            }
            .sheet(item: $flow.options) { optionsSheet(for: $0) }
    }

    private func optionsSheet(for result: SearchResult) -> some View {
        SharedRequestOptionsSheet(
            result: result,
            provider: provider,
            canRequest4K: provider.canRequest4K(result),
            onSubmit: { seasons, is4k in
                Task { await flow.submit(result, seasons: seasons, is4k: is4k, using: provider) }
            }
        )
        .presentationDetents([.medium, .large])
    }
}
