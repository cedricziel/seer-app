import SwiftData

/// Records that a server has been polled and how far its request IDs reached,
/// which separates new requests from old ones entering the polled page.
@Model
final class RequestPollState {
    var serverID: String = ""
    var highestRequestID: Int = 0

    init(serverID: String, highestRequestID: Int) {
        self.serverID = serverID
        self.highestRequestID = highestRequestID
    }
}
