import Kingfisher
import SeerUI
import SwiftUI

/// Full-width "up next" card for the first Continue Watching item.
///
/// Takes only plain, precomputed data (no `MediaItem`, `DownloadManager` or
/// `AppState`) so the caller stays in charge of fetching images, formatting
/// captions/remaining-time text, and resolving download state.
struct ContinueWatchingHeroCard: View {
    /// Uppercased "SERIES · S2 · E4" style caption. Omitted when nil/empty.
    let caption: String?
    let title: String
    /// Remaining-time text (e.g. "1 hr 12 min left"), overridden by the
    /// offline-dimming rule below when applicable.
    let subtitle: String?
    let imageURL: URL?
    /// Watch progress between 0 and 1. Hidden when nil or <= 0.
    let progress: Double?
    let isDownloaded: Bool
    /// True while the app is showing cached/offline data — engages the
    /// dimming + badge rule for this card.
    let showOfflineDimming: Bool
    let onResume: () -> Void
    let onShowDetails: () -> Void
    var contextMenuConfig: MediaContextMenuConfig?
    var contextMenuActions: MediaContextMenuActions?

    /// Below this the text column is too narrow to share a row with the buttons.
    @ScaledMetric(relativeTo: .title3) private var minimumTextWidth: CGFloat = 160

    /// Keeps white text at 4.5:1 or better, even over white artwork.
    private static let scrimOpacity = 0.68
    private static let scrimFadeHeight: CGFloat = 40

    private var isDimmed: Bool {
        showOfflineDimming && !isDownloaded
    }

    private var showDownloadedPill: Bool {
        showOfflineDimming && isDownloaded
    }

    private var displaySubtitle: String? {
        isDimmed ? "Not downloaded" : subtitle
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            VStack(alignment: .leading, spacing: 12) {
                downloadedPillIfNeeded
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 12) {
                        captionBlock
                            .frame(idealWidth: minimumTextWidth, maxWidth: .infinity, alignment: .leading)
                        actions
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        captionBlock
                        actions.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .padding([.horizontal, .bottom], 16)
            .padding(.top, Self.scrimFadeHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { scrim.allowsHitTesting(false) }
            .fixedSize(horizontal: false, vertical: true)
        }
        .background { artworkButton }
        .overlay(alignment: .bottom) { progressBar.allowsHitTesting(false) }
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 6)
        .opacity(isDimmed ? 0.5 : 1)
        .modifier(OptionalContinueWatchingContextMenu(config: contextMenuConfig, actions: contextMenuActions))
    }

    /// Clicking anywhere on the artwork, text included, resumes. VoiceOver
    /// skips it in favour of the labelled Resume button.
    private var artworkButton: some View {
        Button(action: onResume) {
            backdrop
                .allowsHitTesting(false)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDimmed)
        .accessibilityHidden(true)
    }

    private var backdrop: some View {
        GeometryReader { geometry in
            KFImage(imageURL)
                .placeholder { Rectangle().fill(Color.continueWatchingFill) }
                .fade(duration: 0.25)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
        }
    }

    /// Fades in above the text, then stays solid behind it however tall it grows.
    private var scrim: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.clear, .black.opacity(Self.scrimOpacity)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: Self.scrimFadeHeight)
            Color.black.opacity(Self.scrimOpacity)
        }
    }

    private var captionBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let caption, !caption.isEmpty {
                Text(caption.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let displaySubtitle, !displaySubtitle.isEmpty {
                Text(displaySubtitle)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .allowsHitTesting(false)
    }

    private var actions: some View {
        // Stacks at accessibility sizes, where sharing a row would wrap "Resume".
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                detailsButton
                resumeButton
            }
            VStack(alignment: .trailing, spacing: 12) {
                detailsButton
                resumeButton
            }
        }
    }

    private var detailsButton: some View {
        Button(action: onShowDetails) {
            Image(systemName: "info")
                // Fixed, so the glyph stays inside its circle at accessibility sizes.
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(0.2)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Details")
    }

    private var resumeButton: some View {
        Button(action: onResume) {
            Label("Resume", systemImage: "play.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(Capsule().fill(Color.white))
        }
        .buttonStyle(.plain)
        .disabled(isDimmed)
    }

    @ViewBuilder
    private var downloadedPillIfNeeded: some View {
        if showDownloadedPill {
            Text("Downloaded")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.green))
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if let progress, progress > 0 {
            WatchProgressIndicator(progress: progress, height: 3, backgroundColor: .white.opacity(0.3))
        }
    }
}

/// 180×101 (iOS) / 405×228 (tvOS) landscape card for the remaining
/// Continue Watching items.
struct ContinueWatchingLandscapeCard: View {
    let title: String
    let subtitle: String?
    let imageURL: URL?
    /// Watch progress between 0 and 1. Hidden when nil or <= 0.
    let progress: Double?
    let isDownloaded: Bool
    let showOfflineDimming: Bool
    let onResume: () -> Void
    /// Unused on tvOS, where the whole card is one button that resumes.
    let onShowDetails: () -> Void
    var contextMenuConfig: MediaContextMenuConfig?
    var contextMenuActions: MediaContextMenuActions?

    #if os(tvOS)
        private static let cardSize = CGSize(width: 405, height: 228)
        private static let progressHeight: CGFloat = 6
    #else
        private static let cardSize = CGSize(width: 180, height: 101)
        private static let progressHeight: CGFloat = 3
    #endif

    private var isDimmed: Bool {
        showOfflineDimming && !isDownloaded
    }

    private var showDownloadBadge: Bool {
        showOfflineDimming && isDownloaded
    }

    private var displaySubtitle: String? {
        isDimmed ? "Not downloaded" : subtitle
    }

    var body: some View {
        #if os(tvOS)
            Button(action: onResume) {
                card {
                    thumbnail
                    titleBlock
                }
            }
            .buttonStyle(.plain)
            .disabled(isDimmed)
        #else
            card {
                Button(action: onResume) { thumbnail }
                    .buttonStyle(.plain)
                    .disabled(isDimmed)
                    .accessibilityLabel("Resume \(title)")
                    .accessibilityValue(showDownloadBadge ? "Downloaded" : "")
                Button(action: onShowDetails) {
                    titleBlock.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows details")
            }
        #endif
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6, content: content)
            .frame(width: Self.cardSize.width, alignment: .leading)
            .opacity(isDimmed ? 0.5 : 1)
            .modifier(OptionalContinueWatchingContextMenu(config: contextMenuConfig, actions: contextMenuActions))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let displaySubtitle, !displaySubtitle.isEmpty {
                Text(displaySubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: Self.cardSize.width, alignment: .leading)
    }

    private var thumbnail: some View {
        image
            // A poster-shaped fallback overflows the frame and would take the text's clicks.
            .allowsHitTesting(false)
            .frame(width: Self.cardSize.width, height: Self.cardSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .watchProgress(progress, height: Self.progressHeight)
            .overlay(alignment: .bottomTrailing) { playGlyph }
            .overlay(alignment: .topTrailing) { downloadBadgeIfNeeded }
    }

    private var image: some View {
        KFImage(imageURL)
            .placeholder {
                Rectangle().fill(Color.continueWatchingFill).overlay {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .fade(duration: 0.25)
            .resizable()
            .aspectRatio(contentMode: .fill)
    }

    private var playGlyph: some View {
        Image(systemName: "play.circle.fill")
            .font(.title2)
            .foregroundStyle(.white)
            .shadow(radius: 2)
            .padding(6)
    }

    @ViewBuilder
    private var downloadBadgeIfNeeded: some View {
        if showDownloadBadge {
            Image(systemName: "arrow.down.circle.fill")
                .font(.caption)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green)
                .padding(6)
        }
    }
}

/// Applies `.mediaContextMenu` only when both a config and actions are
/// supplied, matching `MediaCard`'s optional-context-menu pattern.
private struct OptionalContinueWatchingContextMenu: ViewModifier {
    let config: MediaContextMenuConfig?
    let actions: MediaContextMenuActions?

    func body(content: Content) -> some View {
        if let config, let actions {
            content.mediaContextMenu(config: config, actions: actions)
        } else {
            content
        }
    }
}

private extension Color {
    static var continueWatchingFill: Color {
        #if os(iOS)
            Color(uiColor: .systemGray5)
        #else
            Color.gray.opacity(0.2)
        #endif
    }
}

#Preview {
    ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            ContinueWatchingHeroCard(
                caption: "Series · S2 · E4",
                title: "Sample Title",
                subtitle: "1 hr 12 min left",
                imageURL: nil,
                progress: 0.4,
                isDownloaded: false,
                showOfflineDimming: false,
                onResume: {},
                onShowDetails: {}
            )
            .padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ContinueWatchingLandscapeCard(
                        title: "Another Title",
                        subtitle: "21 min left",
                        imageURL: nil,
                        progress: 0.7,
                        isDownloaded: true,
                        showOfflineDimming: true,
                        onResume: {},
                        onShowDetails: {}
                    )
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical)
    }
}
