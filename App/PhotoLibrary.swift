import AVFoundation
import Core
import Observation
import os
import Photos
import PhotosUI
import UIKit

/// The one object the screens use. Holds the session, saves it, and makes every PhotoKit call in the app.
@MainActor @Observable
final class PhotoLibrary {
    /// `denied` includes restricted.
    enum Access { case notAsked, denied, limited, full }
    enum DeletePhase { case idle, waiting, unanswered }
    /// `code` looks like "PHPhotosErrorDomain 3301".
    enum DeleteProblem: Equatable { case notSaved, failed(code: String) }

    private(set) var session = ReviewSession()
    private(set) var access: Access = Access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    /// False until the first reading of the library
    private(set) var isLoaded = false
    /// The latest choices aren't on disk. While `isLoaded` is false: the saved progress can't be read right now.
    private(set) var saveFailed = false
    private(set) var deletePhase: DeletePhase = .idle
    /// The view sets nil when its alert closes.
    var deleteProblem: DeleteProblem?
    /// The view sets false when its alert closes.
    var progressWasUnreadable = false

    private let file: ProgressFile
    private let reader = LibraryReader()
    /// Until then nothing can be decided or saved, so choices never replace progress that hasn't been read.
    private var isProgressLoaded = false
    private var unsaved = false
    private var saving: Task<Void, Never>?

    /// Leaves reading the progress to `refresh`: iOS may start the app before the first unlock, when the file is locked.
    init() {
        let url = URL.applicationSupportDirectory.appending(path: "progress.json")
        file = ProgressFile(url: url)
        #if DEBUG
        if CommandLine.arguments.contains("--fresh-progress") { try? FileManager.default.removeItem(at: url) }
        #endif
        reader.onChange = { [weak self] snapshot, hasFullAccess in
            self?.apply(snapshot, hasFullAccess: hasFullAccess)
        }
    }

    // MARK: Library

    /// Loads the saved progress if that hasn't worked yet, asks for access if never asked, then reads the library.
    func refresh() async {
        loadProgress()
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        access = Access(status)
        // Without the progress there are no months to open, so nothing can be decided. The next refresh tries again.
        guard isProgressLoaded, access == .limited || access == .full else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            reader.read { snapshot, hasFullAccess in
                self.apply(snapshot, hasFullAccess: hasFullAccess)
                continuation.resume()
            }
        }
    }

    /// Works at most once, and in one step on the main actor, so it can't replace choices made since.
    private func loadProgress() {
        guard !isProgressLoaded else { return }
        do {
            let decisions = try file.load()
            session = ReviewSession(decisions: decisions ?? [:])
            progressWasUnreadable = decisions == nil
            isProgressLoaded = true
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }

    /// Apple's picker for limited access. What it changes arrives as a library change.
    func selectMorePhotos() {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = windows.first?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
    }

    private func apply(_ snapshot: LibrarySnapshot, hasFullAccess: Bool, deleted: Set<String> = []) {
        let count = session.decisions.count
        session.update(snapshot, hasFullAccess: hasFullAccess, deleted: deleted)
        isLoaded = true
        // An update can only remove decisions, so the count shows every change.
        if session.decisions.count != count { save() }
    }

    // MARK: Decisions

    func openDeck(_ pile: Pile) {
        session.openDeck(pile)
    }

    func decide(_ decision: Decision, _ item: Item) {
        session.decide(decision, item)
        save()
    }

    func undo() {
        session.undo()
        save()
    }

    func rescue(_ item: Item) {
        session.rescue(item)
        save()
    }

    /// Writes the whole file in the background. If a save is running, one more follows it with the newest decisions, so
    /// saves never overlap or run out of order.
    private func save() {
        guard isProgressLoaded else { return }
        unsaved = true
        guard saving == nil else { return }
        saving = Task {
            while unsaved {
                unsaved = false
                let saved = await Self.write(session.decisions, to: file)
                saveFailed = !saved
            }
            saving = nil
        }
    }

    /// Not on the main actor, because writing blocks.
    nonisolated private static func write(_ decisions: [String: Decision], to file: ProgressFile) async -> Bool {
        do {
            try file.save(decisions)
            return true
        } catch {
            return false
        }
    }

    // MARK: Deleting

    /// Returns at once; watch `deletePhase`. The marks are on disk before PhotoKit hears of the batch.
    func deleteMarked() {
        let batch = session.beginDelete()
        guard !batch.isEmpty else { return }
        deletePhase = .waiting
        Task {
            // Every choice starts its own save, so waiting is enough unless the last one failed. Not writing again lets
            // someone with a full iPhone delete what's already marked on disk.
            if saveFailed { save() }
            await saving?.value
            guard !saveFailed else {
                session.endDelete()
                deletePhase = .idle
                deleteProblem = .notSaved
                return
            }

            // PhotoKit sometimes never answers. Then this task just stays suspended and the rest of the app goes on.
            let timer = Task {
                try? await Task.sleep(for: .seconds(30))
                if !Task.isCancelled { deletePhase = .unanswered }
            }
            let (deleted, problem) = await Self.delete(batch)
            reader.read { snapshot, hasFullAccess in
                timer.cancel()    // not before: reading the library can hang too
                self.apply(snapshot, hasFullAccess: hasFullAccess, deleted: deleted)
                self.session.endDelete()
                self.deletePhase = .idle
                self.deleteProblem = problem
            }
        }
    }

    /// `deleted` holds only items that were handed to PhotoKit and that it says it deleted. One that couldn't be found
    /// isn't among them: with limited access it may just be deselected, and then its mark must stay.
    nonisolated private static func delete(
        _ ids: [String]
    ) async -> (deleted: Set<String>, problem: DeleteProblem?) {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return ([], nil) }
        var found: Set<String> = []
        assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
            return (found, nil)
        } catch PHPhotosError.userCancelled {
            return ([], nil)
        } catch {
            let error = error as NSError
            return ([], .failed(code: "\(error.domain) \(error.code)"))
        }
    }

    // MARK: Images and videos

    /// Yields a quick low-quality image if there is one, then the full one, and ends. Throws if the full one can't be
    /// loaded. Ending the task that reads the stream cancels the request. A video gives a still.
    func images(for item: Item, pixels: CGSize, fill: Bool) -> AsyncThrowingStream<UIImage, Error> {
        Self.request(item) { asset, images in
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true
            return PHImageManager.default().requestImage(
                for: asset, targetSize: pixels, contentMode: fill ? .aspectFill : .aspectFit, options: options
            ) { image, info in
                if let image { images.yield(image) }
                if let error = info?[PHImageErrorKey] as? Error {
                    images.finish(throwing: error)
                } else if info?[PHImageResultIsDegradedKey] as? Bool != true {
                    images.finish(throwing: image == nil ? CocoaError(.fileReadUnknown) : nil)
                }
            }
        }
    }

    /// Throws if the video can't be loaded or played. Cancelling the task cancels the request and throws at once, even if
    /// PhotoKit never answers.
    func playerItem(for item: Item) async throws -> AVPlayerItem {
        let answers: AsyncThrowingStream<AVPlayerItem, Error> = Self.request(item) { asset, answers in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .automatic
            options.isNetworkAccessAllowed = true
            return PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { playerItem, info in
                guard let playerItem else {
                    answers.finish(throwing: info?[PHImageErrorKey] as? Error ?? CocoaError(.fileReadUnknown))
                    return
                }
                // Checked here, not by the reader of the stream, who would then have to wait for it after cancelling.
                Task { @MainActor in
                    do {
                        guard try await playerItem.asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
                        answers.yield(playerItem)
                        answers.finish()
                    } catch {
                        answers.finish(throwing: error)
                    }
                }
            }
        }
        // A cancelled stream just ends.
        guard let playerItem = try await answers.first(where: { _ in true }) else { throw CancellationError() }
        return playerItem
    }

    /// In bytes. nil if unknown, such as for a video that's only in iCloud before iOS 27, and for photos. Never downloads.
    func fileSize(of item: Item) async -> Int64? {
        guard item.kind == .video else { return nil }
        let sizes: AsyncThrowingStream<Int64, Error> = Self.request(item) { asset, sizes in
            if let size = Self.dataSize(of: asset), size > 0 {
                sizes.yield(size)
                sizes.finish()
                return nil
            }
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat    // the others may give a smaller copy
            options.isNetworkAccessAllowed = false
            return PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                let video = video as? AVURLAsset    // nil for slow motion, which is a composition
                // PhotoKit doesn't say which thread this is, and asking for the size reads the disk.
                Task.detached {
                    // The app may only be able to read the file while it has the video.
                    let size = withExtendedLifetime(video) {
                        try? video?.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    }
                    if let size { sizes.yield(Int64(size)) }
                    sizes.finish()
                }
            }
        }
        return try? await sizes.first { $0 > 0 }
    }

    /// `PHAssetResource.dataSize` is public from iOS 27 but missing from Xcode 26. With Xcode 27, use the property itself.
    nonisolated private static func dataSize(of asset: PHAsset) -> Int64? {
        guard #available(iOS 27, *) else { return nil }
        let resources = PHAssetResource.assetResources(for: asset)
        let edited = resources.first { $0.type == .fullSizeVideo }
        guard let video = edited ?? resources.first(where: { $0.type == .video }),
              video.responds(to: Selector(("dataSize"))) else { return nil }
        return (video.value(forKey: "dataSize") as? NSNumber)?.int64Value
    }

    /// Looks up the asset, lets `start` make one PhotoKit request for it, and streams the answer. Both run off the main
    /// thread. Ending the task that reads the stream ends it at once and cancels the request. `start` returns nil if it
    /// answered without one.
    nonisolated private static func request<Answer: Sendable>(
        _ item: Item,
        start: @escaping @Sendable (PHAsset, AsyncThrowingStream<Answer, Error>.Continuation) -> PHImageRequestID?
    ) -> AsyncThrowingStream<Answer, Error> {
        AsyncThrowingStream { continuation in
            let request = OSAllocatedUnfairLock<PHImageRequestID?>(initialState: nil)
            // Detached, because looking up the asset blocks.
            let task = Task.detached(priority: .userInitiated) {
                let found = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
                guard let asset = found.firstObject else {
                    continuation.finish(throwing: CocoaError(.fileNoSuchFile))
                    return
                }
                guard let id = start(asset, continuation) else { return }
                // Stored before the check, and read after the cancel below, so one of the two always cancels the request.
                request.withLock { $0 = id }
                if Task.isCancelled { PHImageManager.default().cancelImageRequest(id) }
            }
            continuation.onTermination = { termination in
                // An answered request is left alone: a video that's playing may still be using it.
                guard case .cancelled = termination else { return }
                task.cancel()
                if let id = request.withLock({ $0 }) { PHImageManager.default().cancelImageRequest(id) }
            }
        }
    }
}

private extension Item.Kind {
    /// nil for what the app doesn't show, such as audio
    init?(_ asset: PHAsset) {
        switch asset.mediaType {
        case .video: self = .video
        case .image: self = asset.mediaSubtypes.contains(.photoScreenshot) ? .screenshot : .photo
        default: return nil
        }
    }
}

private extension PhotoLibrary.Access {
    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notAsked
        case .authorized: self = .full
        case .limited: self = .limited
        default: self = .denied
        }
    }
}

/// Reads the library on one serial queue and hands the results to the main actor in the same order, so an older reading
/// never replaces a newer one. Everything but `onChange` is used only on that queue, which makes it safe to share.
private final class LibraryReader: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (_ snapshot: LibrarySnapshot, _ hasFullAccess: Bool) -> Void

    /// Set once, before the first `read`.
    var onChange: Handler?

    private let queue = DispatchQueue(label: "LibraryReader", qos: .userInitiated)
    private var assets: PHFetchResult<PHAsset>?
    private var hasFullAccess = false
    private var isRebuildQueued = false

    /// Call it only once there's access: the first reading also starts listening for changes.
    func read(then handler: @escaping Handler) {
        queue.async { [self] in
            if assets == nil { PHPhotoLibrary.shared().register(self) }
            // Access can change during the fetch. Missing items count as deleted only if it was full before and after.
            let hadFullAccess = Self.isAccessFull
            // One fetch for every kind. If each had its own, one that failed and came back empty would look as if everything
            // of that kind had been deleted, and its marks would be forgotten.
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            assets = PHAsset.fetchAssets(with: options)
            hasFullAccess = hadFullAccess && Self.isAccessFull
            deliver(to: handler)
        }
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        queue.async { [self] in
            guard let assets, let details = changeInstance.changeDetails(for: assets) else { return }
            self.assets = details.fetchResultAfterChanges
            // Never turns true here: a change from before full access was given may still lack items.
            hasFullAccess = hasFullAccess && Self.isAccessFull
            // Goes behind the changes already waiting, so that they share one rebuild.
            guard !isRebuildQueued, let onChange else { return }
            isRebuildQueued = true
            queue.async { [self] in
                isRebuildQueued = false
                deliver(to: onChange)
            }
        }
    }

    private static var isAccessFull: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }

    private func deliver(to handler: @escaping Handler) {
        var items: [Item] = []
        assets?.enumerateObjects { asset, _, _ in
            guard let kind = Item.Kind(asset) else { return }
            items.append(Item(id: asset.localIdentifier, created: asset.creationDate, kind: kind))
        }
        let snapshot = LibrarySnapshot(items)
        let hasFullAccess = hasFullAccess
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(snapshot, hasFullAccess) }
        }
    }
}
