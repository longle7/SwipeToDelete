import Core
import SwiftUI

struct HomeView: View {
    private enum Route: Hashable {
        case deck(Pile, title: String)
        case duplicates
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
                    case .deck(let pile, let title):
                        DeckView(pile: pile, title: title) { path = [route, .bin] }
                    case .duplicates:
                        DuplicatesView { path = [route, .bin] }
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
            Text("Nothing was deleted and nothing is marked for deletion. Everything you've reviewed will come up again.")
        }
        .alert("Nothing was deleted", isPresented: showsDeleteProblem, presenting: library.deleteProblem) { _ in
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
            } else if library.session.months.isEmpty && library.session.items(in: .videos).isEmpty {
                noPhotos
            } else {
                piles
            }
        }
    }

    private var noPhotos: some View {
        ContentUnavailableView {
            Label("No photos or videos", systemImage: "photo.stack")
        } description: {
            Text(library.access == .limited
                ? "This app can only see photos and videos you've selected, and there are none."
                : "There are no photos or videos on this iPhone to go through.")
                .accessibilityIdentifier("home-no-photos")
        } actions: {
            if library.access == .limited { selectMoreButton }
        }
    }

    private var piles: some View {
        List {
            if library.access == .limited {
                Section {
                    Text("Only the photos and videos you've selected are shown.")
                        .accessibilityIdentifier("home-limited")
                    selectMoreButton
                }
            }

            Section {
                BinRow(bin: library.session.bin) { path = [.bin] }
                if library.deletePhase == .unanswered {
                    UnansweredMessage()
                }
            }

            Section {
                DuplicatesRow {
                    if library.scan == .idle { library.startScan() }
                    path = [.duplicates]
                }
                row("Screenshots", .screenshots, identifier: "pile-screenshots")
                row("Videos", .videos, identifier: "pile-videos")
            }

            if !library.session.months.isEmpty {
                Section("Months") {
                    ForEach(library.session.months) { month in
                        row(month.title, .month(month.id), identifier: "month-\(month.id)")
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ pile: Pile, identifier: String) -> some View {
        PileRow(title: title, pile: pile, identifier: identifier) {
            library.openDeck(pile)
            path = [.deck(pile, title: title)]
        }
    }

    private var selectMoreButton: some View {
        Button("Select More Photos") { library.selectMorePhotos() }
            .accessibilityIdentifier("home-select-more")
    }
}

private struct BinRow: View {
    let bin: [Item]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                Label("Review Bin", systemImage: "trash")
                    .foregroundStyle(Color.primary)
                Spacer()
                Text(bin.count, format: .number)
                    .foregroundStyle(Color.secondary)
                Chevron()
            }
        }
        .accessibilityLabel("Review Bin")
        .accessibilityValue(itemCount(bin))
        .accessibilityIdentifier("home-bin")
    }
}

/// A view of its own so that only the rows on screen count what's reviewed.
private struct PileRow: View {
    let title: String
    let pile: Pile
    let identifier: String
    let open: () -> Void

    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        let items = library.session.items(in: pile)
        let reviewed = library.session.reviewedCount(in: items)
        HomeRow(
            title: title,
            detail: items.isEmpty ? itemCount(items) : "\(reviewed.formatted()) of \(items.count.formatted()) reviewed",
            fraction: items.isEmpty ? nil : Double(reviewed) / Double(items.count),
            identifier: identifier,
            open: open
        )
    }
}

/// A view of its own because `scan` changes often, and only this row should be drawn again.
private struct DuplicatesRow: View {
    let open: () -> Void

    @Environment(PhotoLibrary.self) private var library

    var body: some View {
        HomeRow(title: "Duplicates", detail: detail, fraction: nil, identifier: "home-duplicates", open: open)
    }

    private var detail: String {
        switch library.scan {
        case .idle: "Exact copies and similar shots"
        case .running(let progress): "Scanning, \(progress.percent)"
        case .finished: "Scan finished"
        }
    }
}

private struct HomeRow: View {
    let title: String
    let detail: String
    /// nil: no bar
    let fraction: Double?
    let identifier: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                    if let fraction { ProgressView(value: fraction) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Chevron()
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(detail)
        .accessibilityIdentifier(identifier)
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
