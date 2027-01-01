import SwiftUI

public extension View {
    /// Removes the bezel macOS draws behind a button whose label has its own
    /// background. Other platforms keep their default style, which drives tvOS focus.
    func plainButtonStyleOnMac() -> some View {
        #if os(macOS)
            buttonStyle(.plain)
        #else
            self
        #endif
    }
}
