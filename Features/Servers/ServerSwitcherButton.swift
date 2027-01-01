import SeerCore
import SeerUI
import SwiftUI

/// Toolbar button showing current server's avatar that opens the server switcher
struct ServerSwitcherButton: View {
    /// Adds the server's name, where there is more room than a toolbar item.
    var showsName = false
    @EnvironmentObject private var appState: AppState
    @State private var showingSwitcher = false

    var body: some View {
        Button {
            showingSwitcher = true
        } label: {
            HStack(spacing: 4) {
                ServerAvatar(
                    emoji: appState.activeServer?.emoji ?? "🖥️",
                    size: 28
                )
                if showsName, let name = appState.activeServer?.name {
                    Text(name)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2)
                    .fontWeight(.semibold)
            }
            .contentShape(.rect)
        }
        .sheet(isPresented: $showingSwitcher) {
            ServerSwitcherView()
        }
    }
}

#Preview {
    NavigationStack {
        Text("Content")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ServerSwitcherButton()
                }
            }
    }
    .environmentObject(AppState())
}
