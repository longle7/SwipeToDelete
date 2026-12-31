import SwiftUI

@main
struct SwipeToDeleteApp: App {
    @State private var library = PhotoLibrary()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(library)
        }
    }
}
