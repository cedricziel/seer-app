#if !os(tvOS)
    import JellyfinClient
    import SwiftUI

    /// Sidebar column of the Library split view: Home and the server's
    /// libraries, under the switcher for the server they belong to.
    struct LibrarySidebar: View {
        let libraries: [Library]
        let selection: LibraryNavigationState.Section
        let onSelect: (LibraryNavigationState.Section) -> Void

        var body: some View {
            List(selection: selectionBinding) {
                row(.home, title: Text("Home"), systemImage: "house")
                if !libraries.isEmpty {
                    Section("Libraries") {
                        ForEach(libraries) { library in
                            row(
                                .library(library),
                                title: Text(library.name),
                                systemImage: libraryIcon(for: library.collectionType)
                            )
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                ServerSwitcherButton(showsName: true)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
            }
            .navigationTitle("Library")
        }

        private var selectionBinding: Binding<LibraryNavigationState.Section?> {
            Binding(
                get: { selection },
                set: {
                    if let section = $0 {
                        onSelect(section)
                    }
                }
            )
        }

        /// A button, because clicking the row that is already selected does
        /// not write the list's selection, and it has to return to the root.
        private func row(_ section: LibraryNavigationState.Section, title: Text, systemImage: String) -> some View {
            Button {
                onSelect(section)
            } label: {
                Label {
                    title.lineLimit(1)
                } icon: {
                    Image(systemName: systemImage)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .tag(section)
        }
    }
#endif
