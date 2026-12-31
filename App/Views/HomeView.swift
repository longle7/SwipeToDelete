import Core
import SwiftUI

struct HomeView: View {
    private enum Route: Hashable {
        case deck(title: String)
        case bin
    }

    @Environment(PhotoLibrary.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var path: [Route] = []

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Swipe to Delete")
                .saveFailedBanner()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .deck(let title):
                        DeckView(title: title) { path = [route, .bin] }
                    case .bin:
                        BinView()
                    }
                }
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active {
                Task { await library.refresh() }
            }
        }
        .onChange(of: library.access) {
            // Only Home explains missing access; an emptied deck would just say "All done".
            if library.access == .denied { path = [] }
        }
        // Both alerts are here because their news can arrive on any screen.
        .alert("Your saved progress couldn't be read", isPresented: Bindable(library).progressWasUnreadable) {
            Button("OK") {}
        } message: {
            Text("Nothing was deleted and nothing is marked for deletion. Photos you've reviewed will come up again.")
        }
        .alert("Your photos weren't deleted", isPresented: showsDeleteProblem, presenting: library.deleteProblem) { _ in
            Button("OK") {}
        } message: { problem in
            switch problem {
            case .notSaved:
                Text("Your latest choices couldn't be saved, so nothing was deleted. Your iPhone's storage may be full.")
            case .failed(let code):
                Text("Photos couldn't delete these. They're still in the review bin. (\(code))")
            }
        }
    }

    private var showsDeleteProblem: Binding<Bool> {
        Binding(
            get: { library.deleteProblem != nil },
            set: { if !$0 { library.deleteProblem = nil } }
        )
    }

    @ViewBuilder private var content: some View {
        switch library.access {
        // Before the others: the progress is read before access is asked for.
        case let access where access != .denied && !library.isLoaded && library.saveFailed:
            ContentUnavailableView {
                Label("Your saved progress can't be read right now", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Nothing is lost. Close this app and open it again, or restart your iPhone.")
                    .accessibilityIdentifier("home-progress-locked")
            }
        case .notAsked:
            ContentUnavailableView {
                Label("Allow access to your photos", systemImage: "photo.stack")
            } description: {
                Text("Swipe to Delete shows your photos so you can choose which to keep. They never leave your iPhone.")
                    .accessibilityIdentifier("home-not-asked")
            }
        case .denied:
            ContentUnavailableView {
                Label("No access to your photos", systemImage: "lock")
            } description: {
                Text("""
                    Swipe to Delete needs your photos so you can choose which to keep. They never leave your iPhone. In Settings, \
                    tap Photos and choose Full Access. If you can't change it, Screen Time or a work profile may be blocking it.
                    """)
                    .accessibilityIdentifier("home-denied")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("home-open-settings")
            }
        case .limited, .full:
            if !library.isLoaded {
                ProgressView {
                    Text("Loading your photos")
                        .accessibilityIdentifier("home-loading")
                }
            } else if library.session.months.isEmpty {
                noPhotos
            } else {
                months
            }
        }
    }

    private var noPhotos: some View {
        ContentUnavailableView {
            Label("No photos", systemImage: "photo.stack")
        } description: {
            Text(library.access == .limited
                ? "This app can only see photos you've selected, and there are none."
                : "There are no photos on this iPhone to go through.")
                .accessibilityIdentifier("home-no-photos")
        } actions: {
            if library.access == .limited { selectMoreButton }
        }
    }

    private var months: some View {
        List {
            if library.access == .limited {
                Section {
                    Text("Only the photos you've selected are shown.")
                        .accessibilityIdentifier("home-limited")
                    selectMoreButton
                }
            }

            Section {
                BinRow(count: library.session.bin.count) { path = [.bin] }
                if library.deletePhase == .unanswered {
                    UnansweredMessage()
                }
            }

            Section("Months") {
                ForEach(library.session.months) { month in
                    MonthRow(month: month) {
                        library.openDeck(month.id)
                        path = [.deck(title: month.title)]
                    }
                }
            }
        }
    }

    private var selectMoreButton: some View {
        Button("Select More Photos") { library.selectMorePhotos() }
            .accessibilityIdentifier("home-select-more")
    }
}

private struct BinRow: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                Label("Review Bin", systemImage: "trash")
                    .foregroundStyle(Color.primary)
                Spacer()
                Text(count, format: .number)
                    .foregroundStyle(Color.secondary)
                Chevron()
            }
        }
        .accessibilityLabel("Review Bin")
        .accessibilityValue(photoCount(count))
        .accessibilityIdentifier("home-bin")
    }
}

/// A view of its own so that only the rows on screen count their reviewed photos.
private struct MonthRow: View {
    let month: Month
    let open: () -> Void

    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        let reviewed = library.session.reviewedCount(in: month.items)
        let progress = "\(reviewed.formatted()) of \(month.items.count.formatted()) reviewed"
        Button(action: open) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(month.title)
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Text(progress)
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                    ProgressView(value: Double(reviewed), total: Double(month.items.count))
                }
                Chevron()
            }
        }
        .accessibilityLabel(month.title)
        .accessibilityValue(progress)
        .accessibilityIdentifier("month-\(month.id)")
    }
}

/// The rows are buttons, not links, because opening a deck has to happen exactly once per tap.
private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.secondary)
    }
}
