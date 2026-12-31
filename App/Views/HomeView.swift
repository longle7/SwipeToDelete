import SwiftUI

struct HomeView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView("Nothing here yet", systemImage: "photo.stack")
                .navigationTitle("Swipe to Delete")
        }
    }
}
