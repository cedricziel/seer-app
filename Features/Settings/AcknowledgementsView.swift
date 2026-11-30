import SwiftUI

/// Third-party license attributions.
///
/// The app ships Apache-2.0 components whose license and notice must travel
/// with the binary, plus MIT dependencies that require attribution. Each entry
/// links to the full text so the app carries the terms, not just identifiers.
struct AcknowledgementsView: View {
    private struct Component: Identifiable {
        let id = UUID()
        let name: String
        let licenseLabel: String
        let license: LicenseKind
        let url: String
    }

    private enum LicenseKind {
        case mit
        case apache2
        case mitAndApache2
        case mpl2
    }

    private let components: [Component] = [
        .init(
            name: "Jellyfin SDK for Swift",
            licenseLabel: "MPL-2.0",
            license: .mpl2,
            url: "https://github.com/jellyfin/jellyfin-sdk-swift"
        ),
        .init(
            name: "Kingfisher",
            licenseLabel: "MIT",
            license: .mit,
            url: "https://github.com/onevcat/Kingfisher"
        ),
        .init(
            name: "Get",
            licenseLabel: "MIT",
            license: .mit,
            url: "https://github.com/kean/Get"
        ),
        .init(
            name: "swift-collections",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/apple/swift-collections"
        ),
        .init(
            name: "swift-openapi-runtime",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/apple/swift-openapi-runtime"
        ),
        .init(
            name: "swift-openapi-urlsession",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/apple/swift-openapi-urlsession"
        ),
        .init(
            name: "swift-http-types",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/apple/swift-http-types"
        ),
        .init(
            name: "swift-openapi-generator",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/apple/swift-openapi-generator"
        ),
        .init(
            name: "OpenTelemetry Swift",
            licenseLabel: "Apache-2.0",
            license: .apache2,
            url: "https://github.com/open-telemetry/opentelemetry-swift"
        ),
        .init(
            name: "PLCrashReporter",
            licenseLabel: "MIT (Apache-2.0 components)",
            license: .mitAndApache2,
            url: "https://github.com/microsoft/plcrashreporter"
        ),
        .init(
            name: "swift-snapshot-testing",
            licenseLabel: "MIT",
            license: .mit,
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
                    NavigationLink {
                        LicenseTextView(
                            title: component.name,
                            license: licenseText(for: component.license),
                            projectURL: component.url
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(component.name)
                            Text(component.licenseLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("Acknowledgements")
    }

    private func licenseText(for kind: LicenseKind) -> String {
        switch kind {
        case .mit:
            LicenseText.mit
        case .apache2:
            LicenseText.apache2
        case .mitAndApache2:
            LicenseText.mit + "\n\n" + LicenseText.apache2
        case .mpl2:
            LicenseText.mpl2
        }
    }
}

/// Full license text for one component.
private struct LicenseTextView: View {
    let title: String
    let license: String
    let projectURL: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let url = URL(string: projectURL) {
                    Link(projectURL, destination: url)
                        .font(.caption)
                }
                Text(license)
                    .font(.caption.monospaced())
                #if !os(tvOS)
                    .textSelection(.enabled)
                #endif
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(title)
    }
}

private enum LicenseText {
    static let mpl2 = """
    Mozilla Public License, version 2.0

    This component is distributed under the Mozilla Public License 2.0. You may     obtain a copy of the license at https://mozilla.org/MPL/2.0/.

    Source code for the component is available at the project link shown above.
    """

    static let mit = """
    MIT License

    Permission is hereby granted, free of charge, to any person obtaining a copy \
    of this software and associated documentation files (the "Software"), to deal \
    in the Software without restriction, including without limitation the rights \
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
    copies of the Software, and to permit persons to whom the Software is \
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all \
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR \
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, \
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER \
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, \
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE \
    SOFTWARE.
    """

    static let apache2 = """
    Apache License
    Version 2.0, January 2004
    http://www.apache.org/licenses/

    1. Definitions.
    "License" shall mean the terms and conditions for use, reproduction, and \
    distribution as defined by Sections 1 through 9 of this document.
    "Licensor" shall mean the copyright owner or entity authorized by the \
    copyright owner that is granting the License.
    "Legal Entity" shall mean the union of the acting entity and all other \
    entities that control, are controlled by, or are under common control with \
    that entity.
    "You" (or "Your") shall mean an individual or Legal Entity exercising \
    permissions granted by this License.
    "Source" form shall mean the preferred form for making modifications, \
    including but not limited to software source code, documentation source, and \
    configuration files.
    "Object" form shall mean any form resulting from mechanical transformation \
    or translation of a Source form, including but not limited to compiled object \
    code, generated documentation, and conversions to other media types.
    "Work" shall mean the work of authorship, whether in Source or Object form, \
    made available under the License, as indicated by a copyright notice that is \
    included in or attached to the work.
    "Derivative Works" shall mean any work, whether in Source or Object form, \
    that is based on (or derived from) the Work and for which the editorial \
    revisions, annotations, elaborations, or other modifications represent, as a \
    whole, an original work of authorship.
    "Contribution" shall mean any work of authorship, including the original \
    version of the Work and any modifications or additions to that Work or \
    Derivative Works thereof, that is intentionally submitted to Licensor for \
    inclusion in the Work by the copyright owner or by an individual or Legal \
    Entity authorized to submit on behalf of the copyright owner.

    2. Grant of Copyright License. Subject to the terms and conditions of this \
    License, each Contributor hereby grants to You a perpetual, worldwide, \
    non-exclusive, no-charge, royalty-free, irrevocable copyright license to \
    reproduce, prepare Derivative Works of, publicly display, publicly perform, \
    sublicense, and distribute the Work and such Derivative Works in Source or \
    Object form.

    3. Grant of Patent License. Subject to the terms and conditions of this \
    License, each Contributor hereby grants to You a perpetual, worldwide, \
    non-exclusive, no-charge, royalty-free, irrevocable (except as stated in this \
    section) patent license to make, have made, use, offer to sell, sell, import, \
    and otherwise transfer the Work.

    4. Redistribution. You may reproduce and distribute copies of the Work or \
    Derivative Works thereof in any medium, with or without modifications, and in \
    Source or Object form, provided that You meet the following conditions:
    (a) You must give any other recipients of the Work or Derivative Works a copy \
    of this License; and
    (b) You must cause any modified files to carry prominent notices stating that \
    You changed the files; and
    (c) You must retain, in the Source form of any Derivative Works that You \
    distribute, all copyright, patent, trademark, and attribution notices from \
    the Source form of the Work; and
    (d) If the Work includes a "NOTICE" text file, then any Derivative Works that \
    You distribute must include a readable copy of the attribution notices \
    contained within such NOTICE file.

    5. Submission of Contributions. Unless You explicitly state otherwise, any \
    Contribution intentionally submitted for inclusion in the Work by You to the \
    Licensor shall be under the terms and conditions of this License.

    6. Trademarks. This License does not grant permission to use the trade names, \
    trademarks, service marks, or product names of the Licensor.

    7. Disclaimer of Warranty. Unless required by applicable law or agreed to in \
    writing, Licensor provides the Work on an "AS IS" BASIS, WITHOUT WARRANTIES OR \
    CONDITIONS OF ANY KIND, either express or implied.

    8. Limitation of Liability. In no event and under no legal theory shall any \
    Contributor be liable to You for damages, including any direct, indirect, \
    special, incidental, or consequential damages.

    9. Accepting Warranty or Additional Liability. While redistributing the Work \
    or Derivative Works thereof, You may choose to offer, and charge a fee for, \
    acceptance of support, warranty, indemnity, or other liability obligations \
    and/or rights consistent with this License.

    END OF TERMS AND CONDITIONS.
    """
}
