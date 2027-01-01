import SwiftUI

@main
struct NearCastApp: App {
    init() {
        LocalNetworkPermissionTrigger.shared.trigger()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
