/// Decides which network paths the WiFi-only setting lets transfers use.
enum DownloadNetworkPolicy {
    /// Expensive wired paths are tethered hotspots, so they stay blocked.
    static func allowsWiFiOnlyTransfers(usesWiFi: Bool, usesWiredEthernet: Bool, isExpensive: Bool) -> Bool {
        usesWiFi || (usesWiredEthernet && !isExpensive)
    }
}
