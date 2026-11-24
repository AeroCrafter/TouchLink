import SwiftUI

@main
struct TouchLinkApp: App {
    @StateObject private var manager = ConnectionManager()
    var body: some Scene {
        WindowGroup {
            RootView(manager: manager)
                .background(Color.black)
        }
    }
}
