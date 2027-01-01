import Foundation
import Network

/// Triggers the iOS Local Network privacy alert from the main app on first launch.
/// Broadcast Upload Extensions cannot display the system alert directly, so triggering
/// it here ensures iOS grants local network access to both the app and its extension.
final class LocalNetworkPermissionTrigger {
    static let shared = LocalNetworkPermissionTrigger()

    private let queue = DispatchQueue(label: "com.jinn1ng.nearcast.lan-permission")
    private var browser: NWBrowser?
    private var hasTriggered = false

    private init() {}

    func trigger() {
        queue.async { [weak self] in
            guard let self = self, !self.hasTriggered else { return }
            self.hasTriggered = true

            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: "_nearcast._tcp", domain: nil), using: params)
            self.browser = browser
            browser.start(queue: self.queue)

            self.queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.browser?.cancel()
                self?.browser = nil
            }
        }
    }
}
