// tvOS has no local notifications, so it has no settings for them.
#if !os(tvOS)
    import NotificationClient
    import SwiftUI
    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    struct NotificationSettingsView: View {
        @Environment(NotificationManager.self) private var manager: NotificationManager?

        var body: some View {
            Group {
                if let manager {
                    NotificationSettingsList(model: NotificationSettingsViewModel(manager: manager))
                } else {
                    ContentUnavailableView("Notifications unavailable", systemImage: "bell.slash")
                }
            }
            .navigationTitle("Notifications")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    struct NotificationSettingsList: View {
        let model: NotificationSettingsViewModel

        @Environment(\.scenePhase) private var scenePhase
        @State private var saveFailed = false

        var body: some View {
            List {
                permissionSection

                Section("Downloads") {
                    toggle("Download completed", \.downloadCompletionEnabled)
                    toggle("Download failed", \.downloadFailureEnabled)
                }

                Section("Requests") {
                    toggle("Request approved", \.requestApprovedEnabled)
                    toggle("Media available", \.requestAvailableEnabled)
                    toggle("Request declined", \.requestDeclinedEnabled)
                }

                Section {
                    toggle("Everyone's requests", \.everyonesRequestsEnabled)
                } footer: {
                    Text(
                        "When off, you only get notifications about your own requests. "
                            + "When on, you also get them for other people's requests on your Jellyseerr server."
                    )
                }
            }
            .task { await model.refresh() }
            // Permission can change in system Settings while the app is away.
            #if os(macOS)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.refresh() }
                }
            #else
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await model.refresh() }
                    }
                }
            #endif
                .alert("Couldn't save your choice", isPresented: $saveFailed) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Try changing the setting again.")
                }
        }

        private var permissionSection: some View {
            Section {
                switch model.permission {
                case nil:
                    ProgressView()
                case .notAsked:
                    Button("Allow notifications", systemImage: "bell.badge") {
                        Task { await model.requestPermission() }
                    }
                    .accessibilityIdentifier("notifications.allow")
                case .denied:
                    Label("Notifications are turned off", systemImage: "bell.slash")
                    if let settingsURL {
                        Link(destination: settingsURL) {
                            Label("Open Settings", systemImage: "gear")
                        }
                        .accessibilityIdentifier("notifications.openSettings")
                    }
                case .allowed:
                    Label("Notifications are allowed", systemImage: "checkmark.circle")
                }
            } footer: {
                switch model.permission {
                case .notAsked:
                    Text("Your choices below apply once you allow notifications.")
                case .denied:
                    Text("Turn on notifications for Flowmark in system Settings. Your choices below are saved.")
                case nil, .allowed:
                    EmptyView()
                }
            }
        }

        private var settingsURL: URL? {
            #if os(macOS)
                URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
            #else
                URL(string: UIApplication.openNotificationSettingsURLString)
            #endif
        }

        private func toggle(
            _ title: LocalizedStringKey,
            _ keyPath: WritableKeyPath<NotificationPreferenceValues, Bool> & Sendable
        ) -> some View {
            Toggle(title, isOn: Binding(
                get: { model.preferences[keyPath: keyPath] },
                set: { value in
                    Task {
                        do {
                            try await model.set(keyPath, to: value)
                        } catch {
                            saveFailed = true
                        }
                    }
                }
            ))
            .disabled(!model.isLoaded)
        }
    }
#endif
