import JellyseerrClient
import SeerUI
import SwiftUI

// MARK: - Request Options Provider Protocol

/// Protocol for view models that can provide TV details and request options
@MainActor
protocol RequestOptionsProvider: ObservableObject {
    var isLoadingTVDetails: Bool { get }
    var tvDetails: TVDetails? { get }

    var hasSeasons: Bool { get }
    var availableSeasons: [TVDetails.Season] { get }
    func loadTVDetails(tmdbId: Int) async
}

// MARK: - Shared Request Options Sheet

/// A reusable request options sheet that works with any RequestOptionsProvider
struct SharedRequestOptionsSheet<Provider: RequestOptionsProvider>: View {
    let result: SearchResult
    @ObservedObject var provider: Provider
    var canRequest4K: Bool
    let onSubmit: ([Int]?, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var seasonSelection = RequestSeasonSelection()
    @State private var request4K: Bool = false

    private var isTV: Bool {
        result.mediaType == .tvShow
    }

    private var hasMatchingTVDetails: Bool {
        provider.tvDetails?.id == result.id
    }

    private var offersHD: Bool {
        result.isRequestable(is4k: false)
    }

    private var offers4K: Bool {
        canRequest4K && result.isRequestable(is4k: true)
    }

    private var is4K: Bool {
        offers4K && (request4K || !offersHD)
    }

    private var openSeasons: [TVDetails.Season] {
        openSeasons(is4k: is4K)
    }

    private func openSeasons(is4k: Bool) -> [TVDetails.Season] {
        guard hasMatchingTVDetails else { return [] }
        let open = Set(provider.tvDetails?.openSeasons(is4k: is4k).map(\.seasonNumber) ?? [])
        return provider.availableSeasons.filter { open.contains($0.seasonNumber) }
    }

    var body: some View {
        NavigationStack {
            List {
                titleSection
                if isTV {
                    seasonSelectionSection
                }
                if offers4K {
                    fourKSection
                }
            }
            .navigationTitle("Request Options")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Request") { submitRequest() }
                            .fontWeight(.semibold)
                            .disabled(!canSubmit)
                    }
                }
        }
        .onAppear {
            seasonSelection.update(availableSeasons: availableSeasonNumbers)
        }
        .onChange(of: availableSeasonNumbers) {
            seasonSelection.update(availableSeasons: availableSeasonNumbers)
        }
        .onChange(of: request4K) {
            // A choice only carries over if the other quality has the same open seasons.
            let standard = openSeasons(is4k: false).map(\.seasonNumber)
            guard standard != openSeasons(is4k: true).map(\.seasonNumber) else { return }
            seasonSelection = RequestSeasonSelection()
            seasonSelection.update(availableSeasons: availableSeasonNumbers)
        }
    }

    // MARK: - Sections

    private var titleSection: some View {
        Section {
            HStack(spacing: 12) {
                posterView
                titleInfo
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var posterView: some View {
        if let posterPath = result.posterPath {
            AsyncImage(url: URL(string: "https://image.tmdb.org/t/p/w92\(posterPath)")) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 6).fill(Color.mediaPlaceholder)
            }
            .frame(width: 60, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private var titleInfo: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.displayTitle).font(.headline)
            if let year = result.displayYear {
                Text(year).font(.subheadline).foregroundStyle(.secondary)
            }
            MediaTypeBadge(type: result.mediaType == .movie ? .movie : .tvShow)
        }
    }

    private var seasonSelectionSection: some View {
        Section {
            if provider.isLoadingTVDetails {
                HStack {
                    ProgressView()
                    Text("Loading seasons...").foregroundStyle(.secondary)
                }
            } else if !openSeasons.isEmpty {
                selectAllButton
                ForEach(openSeasons, id: \.seasonNumber) { season in
                    seasonButton(for: season)
                }
            } else if hasMatchingTVDetails, provider.tvDetails?.hasNoOpenSeasons(is4k: is4K) == true {
                Text("All seasons are already requested").foregroundStyle(.secondary)
            } else {
                if !hasMatchingTVDetails {
                    Text("Unable to load seasons").foregroundStyle(.secondary)
                } else {
                    Text("No seasons available").foregroundStyle(.secondary)
                }
                Button("Retry") {
                    Task { await provider.loadTVDetails(tmdbId: result.id) }
                }
            }
        } header: {
            Text("Seasons")
        } footer: {
            Text("Select which seasons you want to request")
        }
    }

    private var selectAllButton: some View {
        Button {
            if seasonSelection.selected.count == openSeasons.count {
                seasonSelection.selected.removeAll()
            } else {
                seasonSelection.selected = Set(openSeasons.map(\.seasonNumber))
            }
        } label: {
            HStack {
                Text("Select All")
                Spacer()
                if seasonSelection.selected.count == openSeasons.count {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private func seasonButton(for season: TVDetails.Season) -> some View {
        Button {
            toggleSeason(season.seasonNumber)
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(season.name ?? "Season \(season.seasonNumber)")
                    if let episodeCount = season.episodeCount {
                        Text("\(episodeCount) episodes")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if seasonSelection.selected.contains(season.seasonNumber) {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private var fourKSection: some View {
        Section {
            if offersHD {
                Toggle("Request in 4K", isOn: $request4K)
            } else {
                Text("4K")
            }
        } footer: {
            Text(offersHD ? "Request the 4K version if available" : "Only the 4K version can still be requested")
        }
    }

    // MARK: - Actions

    private func toggleSeason(_ seasonNumber: Int) {
        if seasonSelection.selected.contains(seasonNumber) {
            seasonSelection.selected.remove(seasonNumber)
        } else {
            seasonSelection.selected.insert(seasonNumber)
        }
    }

    private var availableSeasonNumbers: [Int] {
        openSeasons.map(\.seasonNumber)
    }

    private var canSubmit: Bool {
        seasonSelection.canSubmit(
            isTV: isTV,
            isLoading: provider.isLoadingTVDetails,
            availableSeasons: availableSeasonNumbers
        )
    }

    private func submitRequest() {
        guard canSubmit else { return }
        let seasons: [Int]? = isTV ? seasonSelection.seasonsToSubmit(availableSeasons: availableSeasonNumbers) : nil
        onSubmit(seasons, is4K)
    }
}
