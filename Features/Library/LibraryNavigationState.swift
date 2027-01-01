import JellyfinClient
import SwiftUI

/// Where the Library tab is, in both the sidebar and the single-stack layout.
///
/// The two layouts share `path`. The only difference is the open library: its
/// grid is the detail column's root beside the sidebar, and the first pushed
/// screen in a single stack. `adapt(toSidebar:)` moves it between the two.
struct LibraryNavigationState {
    enum Section: Hashable {
        case home
        case library(Library)
    }

    private(set) var section: Section = .home
    /// The layout that `section` and `path` are arranged for. The view draws
    /// this one, so a new stack never has its root or path changed under it:
    /// a live stack drops its path when its root swaps.
    private(set) var isSidebar: Bool?

    var path = NavigationPath() {
        didSet {
            titles = titles.filter { $0.key <= path.count }
            if path.isEmpty {
                pushedLibrary = nil
            }
        }
    }

    /// The library whose grid is at the bottom of `path`.
    private var pushedLibrary: Library?
    /// Titles on the stack, by depth. `NavigationPath` cannot be read back,
    /// and a layout change has to reopen the innermost one.
    private var titles: [Int: MediaItem] = [:]

    /// Shows a sidebar entry at its root, also when it is already selected.
    mutating func select(_ section: Section) {
        self.section = section
        path = NavigationPath()
    }

    /// Pushes a library's grid from the single-stack home screen.
    mutating func open(_ library: Library) {
        path.append(LibraryGridDestination.library(library))
        pushedLibrary = library
    }

    mutating func show(_ title: MediaItem) {
        path.append(title)
        didShow(title)
    }

    /// Records a title that a link pushed, or that going back revealed.
    mutating func didShow(_ title: MediaItem) {
        titles[path.count] = title
    }

    mutating func adapt(toSidebar: Bool) {
        isSidebar = toSidebar
        let title = titles.max { $0.key < $1.key }?.value
        if toSidebar {
            guard let library = pushedLibrary else { return }
            select(.library(library))
        } else {
            guard case let .library(library) = section else { return }
            select(.home)
            open(library)
        }
        if let title {
            show(title)
        }
    }

    /// Picks up renamed libraries and leaves removed ones.
    mutating func reconcile(libraries: [Library]) {
        pushedLibrary = libraries.first { $0.id == pushedLibrary?.id }
        guard case let .library(selected) = section else { return }
        if let current = libraries.first(where: { $0.id == selected.id }) {
            section = .library(current)
        } else {
            select(.home)
        }
    }
}
