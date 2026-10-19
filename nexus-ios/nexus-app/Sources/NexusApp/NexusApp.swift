import SwiftUI

@main
struct NexusApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .onOpenURL { url in
                    model.acceptShared(url)
                }
        }
    }
}
