import JellyseerrClient
import SeerCore
import SeerUI
import SwiftUI

/// View for displaying and managing media requests
struct RequestsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        RequestsContentView(appState: appState)
            .id(appState.serviceConfigurationID)
    }
}

/// Internal view that creates the view model with the correct AppState
private struct RequestsContentView: View {
    @ObservedObject var appState: AppState
    @StateObject private var viewModel: RequestsViewModel
    @State private var selectedRequestDetails: MediaRequest?
    @State private var selectedRequestIdentity = UUID()
    @State private var showActionError = false
    @State private var actionErrorMessage: String?

    init(appState: AppState) {
        self.appState = appState
        _viewModel = StateObject(wrappedValue: RequestsViewModel(appState: appState))
    }

    var body: some View {
        NavigationStack {
            Group {
                if !viewModel.isJellyseerrConfigured {
                    notConfiguredView
                } else if viewModel.isLoading, viewModel.requests.isEmpty {
                    LoadingView(message: "Loading requests...")
                } else if let error = viewModel.errorMessage, viewModel.requests.isEmpty {
                    ErrorView(error: error) {
                        Task {
                            await viewModel.refresh()
                        }
                    }
                } else if viewModel.requests.isEmpty {
                    EmptyContentView(
                        title: "No Requests",
                        systemImage: "list.bullet.clipboard",
                        description: "Your media requests will appear here"
                    )
                } else {
                    requestsList
                }
            }
            .navigationTitle("Requests")
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    ServerSwitcherButton()
                }

                ToolbarItem(placement: .primaryAction) {
                    filterMenu
                }

                ToolbarItem(placement: .primaryAction) {
                    SettingsButton()
                }
            }
            .refreshable {
                await viewModel.refresh()
            }
            .sheet(item: $selectedRequestDetails) { request in
                let identity = selectedRequestIdentity
                RequestDetailsSheet(
                    request: request,
                    displayTitle: viewModel.displayTitle(for: request),
                    canManageRequests: viewModel.canManageRequests,
                    onCancel: {
                        try await viewModel.cancelRequest(request, identity: identity)
                    },
                    onApprove: {
                        Task {
                            do {
                                try await viewModel.approveRequest(request, identity: identity)
                            } catch {
                                actionErrorMessage = error.localizedDescription
                                showActionError = true
                            }
                        }
                    },
                    onDecline: {
                        Task {
                            do {
                                try await viewModel.declineRequest(request, identity: identity)
                            } catch {
                                actionErrorMessage = error.localizedDescription
                                showActionError = true
                            }
                        }
                    }
                )
            }
            .alert("Request Failed", isPresented: $showActionError) {
                Button("OK", role: .cancel) {}
            } message: {
                if let errorMessage = actionErrorMessage {
                    Text(errorMessage)
                }
            }
        }
        .task {
            guard viewModel.isJellyseerrConfigured else { return }
            await viewModel.loadRequests()
            // The SwiftUI `.task` may have been cancelled while the load
            // was in flight (e.g. the user navigated away). Skip starting
            // the polling loop in that case so we don't leak an unscoped
            // scheduler Task that onDisappear has already missed.
            guard !Task.isCancelled else { return }
            viewModel.startAutoRefresh()
        }
        .onDisappear {
            viewModel.stopAutoRefresh()
        }
    }

    // MARK: - Not Configured View

    private var notConfiguredView: some View {
        JellyseerrConnectPrompt(
            title: "Manage Requests",
            description: "Connect Jellyseerr to track and manage media requests.",
            onSuccess: {}
        )
    }

    // MARK: - Filter Menu

    private var filterMenu: some View {
        Menu {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await viewModel.refresh() }
            }
            Section("Filter") {
                ForEach(RequestsViewModel.RequestFilter.allCases, id: \.self) { filter in
                    Button(action: {
                        viewModel.selectedFilter = filter
                        Task {
                            await viewModel.filterChanged()
                        }
                    }, label: {
                        HStack {
                            Text(filter.rawValue)
                            if viewModel.selectedFilter == filter {
                                Image(systemName: "checkmark")
                            }
                        }
                    })
                }
            }

            Section("Sort") {
                ForEach(RequestsViewModel.RequestSort.allCases, id: \.self) { sort in
                    Button(action: {
                        viewModel.selectedSort = sort
                        Task {
                            await viewModel.filterChanged()
                        }
                    }, label: {
                        HStack {
                            Text(sort.rawValue)
                            if viewModel.selectedSort == sort {
                                Image(systemName: "checkmark")
                            }
                        }
                    })
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
        }
    }

    // MARK: - Requests List

    private var requestsList: some View {
        List {
            ForEach(viewModel.requests) { request in
                let identity = viewModel.requestIdentity
                RequestRowView(
                    request: request,
                    displayTitle: viewModel.displayTitle(for: request),
                    posterURL: viewModel.posterURL(for: request),
                    canManageRequests: viewModel.canManageRequests,
                    onViewDetails: {
                        selectedRequestIdentity = identity
                        selectedRequestDetails = request
                    },
                    onCancelRequest: {
                        selectedRequestIdentity = identity
                        selectedRequestDetails = request
                    },
                    onApproveRequest: {
                        Task {
                            do {
                                try await viewModel.approveRequest(request, identity: identity)
                            } catch {
                                actionErrorMessage = error.localizedDescription
                                showActionError = true
                            }
                        }
                    },
                    onDeclineRequest: {
                        Task {
                            do {
                                try await viewModel.declineRequest(request, identity: identity)
                            } catch {
                                actionErrorMessage = error.localizedDescription
                                showActionError = true
                            }
                        }
                    }
                )
                .onTapGesture {
                    selectedRequestIdentity = identity
                    selectedRequestDetails = request
                }
                .onAppear {
                    Task {
                        await viewModel.loadMoreRequestsIfNeeded(currentRequest: request)
                    }
                }
            }

            if viewModel.isLoadingMore {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
    }
}

// MARK: - Request Row View

struct RequestRowView: View {
    let request: MediaRequest
    var displayTitle: String
    var posterURL: URL?
    var canManageRequests: Bool = false
    var onViewDetails: (() -> Void)?
    var onCancelRequest: (() -> Void)?
    var onApproveRequest: (() -> Void)?
    var onDeclineRequest: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            // Poster image or placeholder
            posterView

            // Info
            VStack(alignment: .leading, spacing: 4) {
                Text(displayTitle)
                    .font(.headline)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    MediaTypeBadge(type: request.type == .movie ? .movie : .tvShow)
                    statusBadge
                }

                // Media availability status (downloading, available, etc.)
                if request.status == .approved {
                    mediaAvailabilityBadge
                }

                Text("Requested by \(request.requestedBy.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(request.formattedCreatedAt)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            // Status icon
            statusIcon

            // Disclosure indicator for tap-to-view-details
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contextMenu {
            requestContextMenu
        }
    }

    @ViewBuilder
    private var requestContextMenu: some View {
        // View Details
        if let onViewDetails {
            Button {
                onViewDetails()
            } label: {
                Label("View Details", systemImage: "info.circle")
            }
        }

        // Admin actions for pending requests
        if canManageRequests, request.status == .pending {
            Divider()

            if let onApproveRequest {
                Button {
                    onApproveRequest()
                } label: {
                    Label("Approve", systemImage: "checkmark.circle")
                }
            }

            if let onDeclineRequest {
                Button(role: .destructive) {
                    onDeclineRequest()
                } label: {
                    Label("Decline", systemImage: "xmark.circle")
                }
            }
        }

        // Cancel Request (only for pending requests)
        if canCancel, let onCancelRequest {
            Divider()

            Button(role: .destructive) {
                onCancelRequest()
            } label: {
                Label("Cancel Request", systemImage: "trash")
            }
        }
    }

    private var canCancel: Bool {
        request.status == .pending
    }

    @ViewBuilder
    private var posterView: some View {
        if let url = posterURL ?? request.media.posterPath
            .flatMap({ URL(string: "https://image.tmdb.org/t/p/w92\($0)") }) {
            AsyncImage(url: url) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } placeholder: {
                posterPlaceholder
            }
            .frame(width: 50, height: 75)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            posterPlaceholder
        }
    }

    private var posterPlaceholder: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color.mediaPlaceholder)
            .frame(width: 50, height: 75)
            .overlay {
                Image(systemName: request.type == .movie ? "film" : "tv")
                    .foregroundStyle(.secondary)
            }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch request.status {
        case .pending:
            RequestStatusBadge(status: .pending, style: .full)
        case .approved:
            RequestStatusBadge(status: .approved, style: .full)
        case .declined:
            RequestStatusBadge(status: .declined, style: .full)
        case .failed:
            RequestStatusBadge(status: .failed, style: .full)
        case .completed:
            RequestStatusBadge(status: .completed, style: .full)
        case .unknown:
            RequestStatusBadge(status: .unknown, style: .full)
        }
    }

    @ViewBuilder
    private var mediaAvailabilityBadge: some View {
        let availability = request.media.availabilityStatus
        if availability != .unknown {
            HStack(spacing: 4) {
                Image(systemName: availability.iconName)
                    .font(.caption2)
                Text(availability.displayName)
                    .font(.caption2)
            }
            .foregroundStyle(availabilityColor(for: availability))
        }
    }

    private func availabilityColor(for status: MediaRequest.MediaAvailabilityStatus) -> Color {
        switch status {
        case .unknown: .secondary
        case .pending: .orange
        case .processing: .blue
        case .partiallyAvailable: .yellow
        case .available: .green
        case .blocklisted, .deleted: .red
        }
    }

    private var statusIcon: some View {
        Image(systemName: request.status.iconName)
            .font(.title2)
            .foregroundStyle(statusColor)
    }

    private var statusColor: Color {
        switch request.status {
        case .pending: .orange
        case .approved: .blue
        case .declined: .red
        case .failed: .red
        case .completed: .green
        case .unknown: .secondary
        }
    }
}

// MARK: - Request Details Sheet

struct RequestDetailsSheet: View {
    let request: MediaRequest
    var displayTitle: String
    var canManageRequests: Bool = false
    var onCancel: (() async throws -> Void)?
    var onApprove: (() -> Void)?
    var onDecline: (() -> Void)?
    @State private var showCancelConfirmation = false
    @State private var isCancelling = false
    @State private var cancellationError: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Details") {
                    LabeledContent("Title", value: displayTitle)
                    LabeledContent("Type", value: request.type == .movie ? "Movie" : "TV Show")
                    LabeledContent("Status", value: request.status.displayName)
                    LabeledContent("Requested by", value: request.requestedBy.displayName)
                    LabeledContent("Requested", value: request.formattedCreatedAt)
                }

                if request.status == .pending, onCancel != nil {
                    Section {
                        Button(role: .destructive) {
                            showCancelConfirmation = true
                        } label: {
                            if isCancelling {
                                HStack {
                                    ProgressView()
                                    Text("Cancelling Request…")
                                }
                            } else {
                                Label("Cancel Request", systemImage: "trash")
                            }
                        }
                        .disabled(isCancelling)

                        if let cancellationError {
                            Text(cancellationError)
                                .foregroundStyle(.red)
                            Button("Retry Cancellation") {
                                cancelRequest()
                            }
                            .disabled(isCancelling)
                        }
                    } header: {
                        Text("Cancellation")
                    }
                }

                if canManageRequests, request.status == .pending {
                    Section("Actions") {
                        Button {
                            onApprove?()
                            dismiss()
                        } label: {
                            Label("Approve Request", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }

                        Button(role: .destructive) {
                            onDecline?()
                            dismiss()
                        } label: {
                            Label("Decline Request", systemImage: "xmark.circle.fill")
                        }
                    }
                }
            }
            .disabled(isCancelling)
            .navigationTitle("Request Details")
            .alert("Cancel Request?", isPresented: $showCancelConfirmation) {
                Button("Cancel Request", role: .destructive) {
                    cancelRequest()
                }
                Button("Keep Request", role: .cancel) {}
            } message: {
                Text("Cancel the request for \(displayTitle)?")
            }
            .interactiveDismissDisabled(isCancelling)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Done") {
                            dismiss()
                        }
                        .disabled(isCancelling)
                    }
                }
        }
    }

    private func cancelRequest() {
        guard !isCancelling, let onCancel else { return }
        isCancelling = true
        cancellationError = nil
        Task { @MainActor in
            defer { isCancelling = false }
            do {
                try await onCancel()
                dismiss()
            } catch {
                cancellationError = "Couldn’t cancel the request. \(error.localizedDescription)"
            }
        }
    }
}

#Preview {
    RequestsView()
        .environmentObject(AppState())
}
