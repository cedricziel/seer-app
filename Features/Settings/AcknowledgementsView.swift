import SwiftUI

/// Third-party license attributions.
///
/// The app ships Apache-2.0 components whose notices must travel with the
/// binary, plus MIT dependencies that require attribution. Keeping the list
/// in-app is the simplest durable way to satisfy both.
struct AcknowledgementsView: View {
    private struct Component: Identifiable {
        let id = UUID()
        let name: String
        let license: String
        let url: String
    }

    private let components: [Component] = [
        .init(
            name: "Jellyfin SDK for Swift",
            license: "MPL-2.0",
            url: "https://github.com/jellyfin/jellyfin-sdk-swift"
        ),
        .init(name: "Kingfisher", license: "MIT", url: "https://github.com/onevcat/Kingfisher"),
        .init(name: "Get", license: "MIT", url: "https://github.com/kean/Get"),
        .init(name: "swift-collections", license: "Apache-2.0", url: "https://github.com/apple/swift-collections"),
        .init(
            name: "OpenTelemetry Swift",
            license: "Apache-2.0",
            url: "https://github.com/open-telemetry/opentelemetry-swift"
        ),
        .init(name: "PLCrashReporter", license: "Apache-2.0", url: "https://github.com/microsoft/plcrashreporter"),
        .init(
            name: "swift-openapi-generator",
            license: "Apache-2.0",
            url: "https://github.com/apple/swift-openapi-generator"
        ),
        .init(
            name: "swift-snapshot-testing",
            license: "MIT",
            url: "https://github.com/pointfreeco/swift-snapshot-testing"
        )
    ]

    var body: some View {
        List {
            Section {
                Text("Flowmark is built with open source software. Thank you to the maintainers.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Components") {
                ForEach(components) { component in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(component.name)
                        Text(component.license)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let url = URL(string: component.url) {
                            Link(component.url, destination: url)
                                .font(.caption2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
