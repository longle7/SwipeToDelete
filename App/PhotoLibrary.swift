import AVFoundation
import Core
import CryptoKit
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
    enum Scan: Equatable {
        /// None since the app started, or cancelled
        case idle
        /// 0...1, never goes back
        case running(Double)
        /// `found`: groups. `unchecked`: photos. `comparedLooks` is false if fingerprints mean nothing here.
        case finished(found: Int, unchecked: Int, comparedLooks: Bool)
    }

    private(set) var session = ReviewSession()
    private(set) var access: Access = Access(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    /// False until the first reading of the library
    private(set) var isLoaded = false
    /// The latest choices aren't on disk. While `isLoaded` is false: the saved progress can't be read right now.
    private(set) var saveFailed = false
    private(set) var deletePhase: DeletePhase = .idle
    /// The groups it found are in `session.groups`.
    private(set) var scan: Scan = .idle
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
    private var scanning: Task<Void, Never>?
    private var timesInBackground = 0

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
        // UIKit posts it on the main thread, and without a queue it arrives in the same step.
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.timesInBackground += 1 }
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
        guard isProgressLoaded, access == .limited || access == .full else { return cancelScan() }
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

    /// Pass the group as it's on the screen: only its photos are marked.
    func accept(_ group: DuplicateGroup, keeping keeper: ScannedPhoto) {
        session.accept(group, keeping: keeper)
        save()
    }

    func skip(_ group: DuplicateGroup) {
        session.skip(group)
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
        let batch = try? await run(on: lookups) {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var found: Set<String> = []
            assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
            return (assets, found)
        }
        guard let (assets, found) = batch, !found.isEmpty else { return ([], nil) }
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
            let resources = PHAssetResource.assetResources(for: asset)
            let video = resources.first { $0.type == .fullSizeVideo } ?? resources.first { $0.type == .video }
            if let size = video.flatMap(Self.dataSize) {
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
                Self.lookups.async {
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

    /// nil if unknown. `PHAssetResource.dataSize` is public from iOS 27 but missing from Xcode 26. With Xcode 27, use the
    /// property itself.
    nonisolated private static func dataSize(of resource: PHAssetResource) -> Int64? {
        guard #available(iOS 27, *), resource.responds(to: Selector(("dataSize"))),
              let size = (resource.value(forKey: "dataSize") as? NSNumber)?.int64Value, size > 0 else { return nil }
        return size
    }

    // MARK: Waiting for Photos

    /// Every lookup for a card, a cell or the delete batch. Nothing that waits for Photos may run on Swift's shared pool: it
    /// has about one thread per core, so a few lookups that are never answered would stop saving too.
    nonisolated private static let lookups = DispatchQueue(label: "Lookups", qos: .userInitiated)

    /// Waits for `work` without holding a thread of Swift's pool. Throws at once if the task is cancelled, and after a minute
    /// with `givesUp`, even if `work` never returns.
    nonisolated private static func run<Answer: Sendable>(
        on queue: DispatchQueue, givesUp: Bool = false, _ work: @escaping @Sendable () -> Answer
    ) async throws -> Answer {
        let (answers, continuation) = AsyncStream<Answer>.makeStream()
        queue.async {
            continuation.yield(work())
            continuation.finish()
        }
        let timer: Task<Void, Never>? = givesUp ? Task {
            try? await Task.sleep(for: .seconds(60))
            continuation.finish()
        } : nil
        defer { timer?.cancel() }
        // A cancelled stream just ends, too.
        guard let answer = await answers.first(where: { _ in true }) else { throw CancellationError() }
        return answer
    }

    /// Looks up the asset, lets `start` make one PhotoKit request for it, and streams the answer. Both run off the main
    /// thread. Ending the task that reads the stream ends it at once and cancels the request. `start` returns nil if it
    /// answered without one.
    nonisolated private static func request<Answer: Sendable>(
        _ item: Item,
        start: @escaping @Sendable (PHAsset, AsyncThrowingStream<Answer, Error>.Continuation) -> PHImageRequestID?
    ) -> AsyncThrowingStream<Answer, Error> {
        AsyncThrowingStream { continuation in
            let requests = Requests()
            continuation.onTermination = { termination in
                // An answered request is left alone: a video that's playing may still be using it.
                if case .cancelled = termination { requests.cancel() }
            }
            lookups.async {
                guard !requests.areCancelled else { return }
                let found = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
                guard let asset = found.firstObject else {
                    continuation.finish(throwing: CocoaError(.fileNoSuchFile))
                    return
                }
                guard let id = start(asset, continuation) else { return }
                requests.add { PHImageManager.default().cancelImageRequest(id) }
            }
        }
    }
}

// MARK: - Duplicates

extension PhotoLibrary {
    /// Drops the last scan's groups. Ignored while one runs or without photos.
    func startScan() {
        if case .running = scan { return }
        guard access == .limited || access == .full, !session.months.isEmpty else { return }
        session.offer([])
        scan = .running(0)
        UIApplication.shared.isIdleTimerDisabled = true
        scanning = Task(priority: .utility) {
            let found = try? await findDuplicates()
            // In one step with what follows. After a cancel there's nothing left to do, and the next scan may be running.
            guard !Task.isCancelled else { return }
            guard let found else { return endScan(.idle) }
            session.offer(found.groups)
            endScan(.finished(
                found: session.groups.count, unchecked: found.unchecked, comparedLooks: found.comparedLooks
            ))
        }
    }

    /// Back to `.idle` at once, even if Photos never answers. Nothing was marked.
    func cancelScan() {
        guard case .running = scan else { return }
        scanning?.cancel()
        endScan(.idle)
    }

    /// Every scan ends here, so the iPhone always gets its auto-lock back.
    private func endScan(_ result: Scan) {
        scan = result
        scanning = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func showProgress(_ progress: Double) {
        if !Task.isCancelled { scan = .running(progress) }
    }

    /// Throws if it's cancelled, or if Photos doesn't list the photos within a minute.
    nonisolated private func findDuplicates() async throws
        -> (groups: [DuplicateGroup], unchecked: Int, comparedLooks: Bool) {
        let photos = try await inForeground {
            try await Self.run(on: Self.scanQueue(), givesUp: true) { Self.photosToScan() }
        }
        var unchecked: Set<String> = []
        var bytes: [String: Int64] = [:]

        // Exact copies: each step only looks at what the last one left over.
        let sameDimensions = photos.sets { [$0.width, $0.height] }.flatMap { $0 }
        var beginnings: [String: FileDigest] = [:]
        try await inChunks(sameDimensions, progress: 0...0.35) { asset, _, requests, answer in
            let original = PHAssetResource.assetResources(for: asset).first { $0.type == .photo }
            guard let original else { return answer(nil) }
            Self.read(original, upTo: 65_536, requests, then: answer)
        } use: { (photo, beginning: FileDigest?) in
            beginnings[photo.id] = beginning
            if beginning == nil { unchecked.insert(photo.id) }
        }

        let sameBeginning = sameDimensions.sets { beginnings[$0.id] }.flatMap { $0 }
        var files: [String: [FileDigest]] = [:]
        try await inChunks(sameBeginning, progress: 0.35...0.4) { asset, _, requests, answer in
            Self.readFiles(of: asset, requests, then: answer)
        } use: { (photo, digests: [FileDigest]?) in
            files[photo.id] = digests
            bytes[photo.id] = digests.map(FileDigest.bytes)
            if digests == nil { unchecked.insert(photo.id) }
        }

        // Similar shots
        let copies = sameBeginning.sets { files[$0.id] }
        let onlyCopies = DuplicateFinder<Fingerprint>(photos: photos, exactCopies: copies) { $0.distance(to: $1) }
        var finder = onlyCopies
        var notCompared: Set<String> = []
        var comparedLooks = false
        if let fingerprinter = try await inForeground({ await Self.fingerprinter() }) {
            comparedLooks = try await inChunks(finder.toCompare, progress: 0.4...0.9) { asset, queue, requests, answer in
                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat    // a single answer
                options.isNetworkAccessAllowed = false
                let id = PHImageManager.default().requestImage(
                    for: asset, targetSize: CGSize(width: 256, height: 256), contentMode: .aspectFit, options: options
                ) { image, info in
                    guard let picture = image?.cgImage, info?[PHImageResultIsDegradedKey] as? Bool != true else {
                        return answer(nil)
                    }
                    // One after the other, and not here: Photos may answer on the main thread.
                    queue.async { answer(requests.areCancelled ? nil : fingerprinter.fingerprint(of: picture)) }
                }
                requests.add { PHImageManager.default().cancelImageRequest(id) }
            } stillWorks: {
                // If Vision breaks halfway, its fingerprints may all be the same and still differ from the control picture's
                // good one. Then it can't tell the two control pictures apart any more either.
                await Self.fingerprinter() != nil
            } use: { (photo, fingerprint: Fingerprint?) in
                if let fingerprint { finder.add(fingerprint, of: photo) } else { notCompared.insert(photo.id) }
            }
        }
        // If Vision broke halfway, what it said before is dropped too: the screen says that only exact copies were searched
        // for.
        if comparedLooks { unchecked.formUnion(notCompared) } else { finder = onlyCopies }

        // The sizes that are still missing, which help to choose the keeper
        var groups = finder.groups()
        let unsized = groups.flatMap(\.photos).filter { bytes[$0.id] == nil }
        try await inChunks(unsized, progress: 0.9...1) { asset, _, requests, answer in
            let resources = PHAssetResource.assetResources(for: asset)
            let sizes = resources.compactMap(Self.dataSize)
            if !sizes.isEmpty && sizes.count == resources.count { return answer(sizes.reduce(0, +)) }
            Self.readFiles(of: asset, requests) { answer($0.map(FileDigest.bytes)) }
        } use: { (photo, size: Int64?) in
            bytes[photo.id] = size
        }
        for group in groups.indices {
            for photo in groups[group].photos.indices {
                groups[group].photos[photo].bytes = bytes[groups[group].photos[photo].id]
            }
        }
        return (groups, unchecked.count, comparedLooks)
    }

    /// Everything that can have a duplicate, newest first. Bursts are left out until #5.
    nonisolated private static func photosToScan() -> [ScannedPhoto] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        var photos: [ScannedPhoto] = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in
            guard asset.burstIdentifier == nil, let kind = Item.Kind(asset) else { return }
            photos.append(ScannedPhoto(
                item: Item(
                    id: asset.localIdentifier, created: asset.creationDate, kind: kind, modified: asset.modificationDate
                ),
                width: asset.pixelWidth, height: asset.pixelHeight, isFavorite: asset.isFavorite
            ))
        }
        return photos
    }

    // MARK: Steps of a scan

    /// A new one for every step, so that a call that never returns holds up neither the rest of the scan nor the next one.
    nonisolated private static func scanQueue() -> DispatchQueue {
        DispatchQueue(label: "Scan", qos: .utility, autoreleaseFrequency: .workItem)
    }

    /// nil if fingerprints mean nothing here, or if Vision doesn't answer within a minute
    nonisolated private static func fingerprinter() async -> Fingerprinter? {
        try? await run(on: scanQueue(), givesUp: true) { Fingerprinter() }
    }

    /// Changes whenever the app has been in the background; nil while it's there.
    private var visit: Int? { UIApplication.shared.applicationState == .background ? nil : timesInBackground }

    /// Waits while the app is in the background, where Photos and Vision may fail, and does the step again if the app went
    /// there in the meantime.
    nonisolated private func inForeground<Answer>(_ step: () async throws -> Answer) async throws -> Answer {
        while true {
            guard let start = await visit else {
                try await Task.sleep(for: .seconds(1))
                continue
            }
            let answer = try await step()
            try Task.checkCancellation()
            if await visit == start { return answer }
        }
    }

    /// Calls `ask` for every photo, 32 at a time so that memory stays flat, and then `use` in the order of `photos`. An
    /// answer is nil if Photos can't give it or takes more than a minute. Stops and returns false if `stillWorks` says no after
    /// a chunk.
    @discardableResult
    nonisolated private func inChunks<Answer: Sendable>(
        _ photos: [ScannedPhoto], progress: ClosedRange<Double>,
        ask: @escaping @Sendable (PHAsset, DispatchQueue, Requests, @escaping @Sendable (Answer?) -> Void) -> Void,
        stillWorks: () async -> Bool = { true },
        use: (ScannedPhoto, Answer?) -> Void
    ) async throws -> Bool {
        for start in stride(from: 0, to: photos.count, by: 32) {
            let chunk = photos[start..<min(start + 32, photos.count)]
            let answers = try await inForeground { () -> [String: Answer]? in
                let answers = await Self.answers(about: chunk.map(\.id), ask: ask)
                return await stillWorks() ? answers : nil
            }
            guard let answers else { return false }
            for photo in chunk { use(photo, answers[photo.id]) }
            let done = Double(chunk.endIndex) / Double(photos.count)
            await showProgress(progress.lowerBound + done * (progress.upperBound - progress.lowerBound))
            let heat = ProcessInfo.processInfo.thermalState
            if heat == .serious || heat == .critical { try await Task.sleep(for: .seconds(2)) }
        }
        return true
    }

    /// Looks up the assets and calls `ask` for each. Returns at once if the task is cancelled, and after a minute with what's
    /// there by then, so that one photo can't stop every scan. Either way, what's still running is cancelled.
    nonisolated private static func answers<Answer: Sendable>(
        about ids: [String],
        ask: @escaping @Sendable (PHAsset, DispatchQueue, Requests, @escaping @Sendable (Answer?) -> Void) -> Void
    ) async -> [String: Answer] {
        let requests = Requests()
        let (stream, continuation) = AsyncStream<(id: String, answer: Answer?)>.makeStream()
        let queue = scanQueue()
        queue.async {
            var missing = Set(ids)
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
                guard !requests.areCancelled else { return }
                let id = asset.localIdentifier
                missing.remove(id)
                ask(asset, queue, requests) { continuation.yield((id, $0)) }
            }
            for id in missing { continuation.yield((id, nil)) }
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(60))
            continuation.finish()
        }
        defer { timer.cancel() }

        var answers: [String: Answer?] = [:]
        for await (id, answer) in stream {
            // Only the first answer counts: see `read`.
            if !answers.keys.contains(id) { answers.updateValue(answer, forKey: id) }
            if answers.count == ids.count { break }
        }
        if answers.count < ids.count { requests.cancel() }
        return answers.compactMapValues { $0 }
    }

    /// Reads a file of a photo, or its first `limit` bytes, piece by piece. nil if it can't be read, which includes a file
    /// that isn't on the iPhone: nothing is downloaded. It may answer once more after the first `limit` bytes.
    nonisolated private static func read(
        _ file: PHAssetResource, upTo limit: Int = .max, _ requests: Requests, then answer: @escaping (FileDigest?) -> Void
    ) {
        let type = file.type.rawValue
        var hash = SHA256()
        var length = 0
        func finish() {
            // Two files that gave no bytes would be equal without being copies.
            answer(length > 0 ? FileDigest(type: type, length: Int64(length), sha256: hash.finalize()) : nil)
        }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let request = Requests()
        requests.add { request.cancel() }
        // Photos calls the two closures one after the other, never at the same time.
        let id = PHAssetResourceManager.default().requestData(for: file, options: options) { piece in
            guard length < limit else { return }
            let piece = piece.prefix(limit - length)
            hash.update(data: piece)
            length += piece.count
            if length == limit {
                finish()
                request.cancel()
            }
        } completionHandler: { error in
            if error == nil { finish() } else { answer(nil) }
        }
        request.add { PHAssetResourceManager.default().cancelDataRequest(id) }
    }

    /// Every file of a photo, such as the original, its edit, the edited version and a Live Photo's video. nil if one can't be
    /// read.
    nonisolated private static func readFiles(
        of asset: PHAsset, _ requests: Requests, then answer: @escaping ([FileDigest]?) -> Void
    ) {
        let files = PHAssetResource.assetResources(for: asset).sorted { $0.type.rawValue < $1.type.rawValue }
        func readNext(after digests: [FileDigest]) {
            guard digests.count < files.count else { return answer(digests.isEmpty ? nil : digests) }
            read(files[digests.count], requests) { digest in
                guard let digest else { return answer(nil) }
                readNext(after: digests + [digest])
            }
        }
        readNext(after: [])
    }
}

/// What's known of a file of a photo after reading it. Equal only if every byte is.
private struct FileDigest: Hashable, Sendable {
    let type: Int    // PHAssetResourceType
    let length: Int64
    let sha256: SHA256Digest

    /// Of all files together
    static func bytes(_ files: [FileDigest]) -> Int64 { files.reduce(0) { $0 + $1.length } }
}

/// How to cancel what Photos was asked for. A request's ID is known only after it was made, and by then it may be cancelled
/// already, so whichever of the two comes second cancels it.
private struct Requests: Sendable {
    /// nil once they're cancelled
    private let cancels = OSAllocatedUnfairLock<[@Sendable () -> Void]?>(initialState: [])

    var areCancelled: Bool { cancels.withLock { $0 == nil } }

    func add(_ cancel: @escaping @Sendable () -> Void) {
        let isLate = cancels.withLock { cancels in
            cancels?.append(cancel)
            return cancels == nil
        }
        if isLate { cancel() }
    }

    func cancel() {
        let all = cancels.withLock { cancels in
            defer { cancels = nil }
            return cancels
        }
        all?.forEach { $0() }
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
            items.append(Item(
                id: asset.localIdentifier, created: asset.creationDate, kind: kind, modified: asset.modificationDate
            ))
        }
        let snapshot = LibrarySnapshot(items)
        let hasFullAccess = hasFullAccess
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(snapshot, hasFullAccess) }
        }
    }
}
