# Architecture

How the app works, the Swift signatures its parts share, the saved file, and what happens when something fails.

## Parts

| Part | Does | Written by |
|---|---|---|
| `Core/Sources/Core/LibrarySnapshot.swift` | `Item`, `Month`, `LibrarySnapshot`: one reading of the photo library, grouped by month | backend |
| `Core/Sources/Core/ReviewSession.swift` | Every rule about decisions, the deck, undo, the bin and the batch being deleted | backend |
| `Core/Sources/Core/ProgressFile.swift` | Reads and writes the saved decisions | backend |
| `App/PhotoLibrary.swift` | `PhotoLibrary`: the one object the screens use. Holds the session, saves it, and makes every PhotoKit call | backend |
| `App/SwipeToDeleteApp.swift` | Creates one `PhotoLibrary` in `@State` and passes it on with `.environment` | frontend |
| `App/Views/` | Home, deck, bin | frontend |

- A swipe goes view → `PhotoLibrary.decide` → `ReviewSession` (in memory) → save. It never touches PhotoKit.
- A library change goes PhotoKit → new `LibrarySnapshot`, built in the background → `ReviewSession.update` on the main actor.

Decisions belong to a photo's `localIdentifier`, not to a month, so every pile a photo is in shares one decision.

## Shared signatures

### Core

```swift
public enum Decision: String, Codable, Sendable { case keep, delete }   // exists already

public struct Item: Identifiable, Hashable, Sendable {
    public let id: String            // PHAsset.localIdentifier
    public let created: Date?
    public init(id: String, created: Date?)
}

public struct Month: Identifiable, Sendable {
    public let id: String            // "2026-12", or "undated"
    public let start: Date?          // first moment of the month; nil for "undated"
    public let items: [Item]         // newest first
}

public struct LibrarySnapshot: Sendable {
    public init(_ items: [Item] = [], calendar: Calendar = .current)    // sorts and groups: call it off the main thread
    public var isEmpty: Bool { get }
    public subscript(id: String) -> Item? { get }
    public let months: [Month]       // newest first, "undated" last
}

public struct ReviewSession: Sendable {
    public init(decisions: [String: Decision] = [:])

    public private(set) var decisions: [String: Decision]   // what is saved
    public var months: [Month] { get }
    public private(set) var bin: [Item]                     // marked and in the library, newest first
    public private(set) var deck: [Item]                    // cards left in the open deck, the one to decide first
    public private(set) var deleting: Set<String>           // batch handed to PhotoKit and not answered yet
    public var canUndo: Bool { get }
    public func reviewedCount(in items: [Item]) -> Int

    public mutating func openDeck(_ id: Month.ID)           // fills the deck and clears the undo history
    public mutating func decide(_ decision: Decision, _ item: Item)   // ignored unless item is deck.first
    public mutating func undo()
    public mutating func rescue(_ item: Item)               // marked → kept
    public mutating func beginDelete() -> [String]          // the whole bin; [] if it's empty or a delete is running
    public mutating func endDelete()
    public mutating func update(_ snapshot: LibrarySnapshot, hasFullAccess: Bool, deleted: Set<String> = [])
}

public struct ProgressFile: Sendable {
    public init(url: URL)
    public func load() throws -> [String: Decision]?        // see "Saved progress"
    public func save(_ decisions: [String: Decision]) throws   // blocking and atomic: call it off the main thread
}
```

### App

```swift
@MainActor @Observable
final class PhotoLibrary {
    enum Access { case notAsked, denied, limited, full }    // denied includes restricted
    enum DeletePhase { case idle, waiting, unanswered }
    enum DeleteProblem: Equatable { case notSaved, failed(code: String) }   // code: "PHPhotosErrorDomain 3301"

    init()                                                  // doesn't read the saved progress; refresh() does

    private(set) var session: ReviewSession
    private(set) var access: Access
    private(set) var isLoaded: Bool                         // false until the progress and the library have been read
    private(set) var saveFailed: Bool                       // the latest choices aren't on disk; while !isLoaded: progress can't be read
    private(set) var deletePhase: DeletePhase
    var deleteProblem: DeleteProblem?                       // the view sets nil when its alert closes
    var progressWasUnreadable: Bool                         // the view sets false when its alert closes

    func refresh() async                                    // loads the progress, asks for access if never asked, reads the library
    func selectMorePhotos()                                 // Apple's picker for limited access

    func openDeck(_ id: Month.ID)
    func decide(_ decision: Decision, _ item: Item)
    func undo()
    func rescue(_ item: Item)
    func deleteMarked()                                     // returns at once; watch deletePhase

    func images(for item: Item, pixels: CGSize, fill: Bool) -> AsyncThrowingStream<UIImage, Error>
}
```

No method throws to a view. Views read `session` and never change it directly.

## Saved progress

`Application Support/progress.json`:

```json
{"decisions": {"8A1C…/L0/001": "delete", "77F0…/L0/001": "keep"}}
```

No entry means not reviewed. The outer object leaves room for more keys later. Nothing else is saved: undo history, the open
deck and a running delete last only while the app runs.

**Speed.** At 50,000 decisions the file is 2.7 MB. Measured with Swift 6.2 on Linux on a PC: about 0.15 s to save, 0.13–0.22 s
to load, 0.002 s for a swipe in memory. So:
- Every change starts a background save of the whole file. If one is already running, one more follows with the newest state;
  saves never overlap or run out of order. A crash can lose the last swipe or two, and those photos just come up again.
- A failed save sets `saveFailed`. Because each save writes everything, the next one that works repairs it.
- Loading runs at the start of `refresh()`, not in `init()`: iOS may start the app before the first unlock after a restart, when
  the file is locked. It succeeds once per launch, in one step on the main actor. Until then the library isn't read, so nothing
  can be decided, and nothing is saved. So choices never overwrite a file that hasn't been read, and loading never replaces
  choices.
- Limit: every swipe rewrites the file. If that proves too much on a real library, append single decisions to a log instead.

**Unreadable file.** `load()` returns:

| Situation | Result |
|---|---|
| No file yet (only a "no such file" error counts) | `[:]` |
| Can be read but not decoded | Renames it to `progress-unreadable-<unix time>.json` and returns `nil`. The app starts with no decisions and sets `progressWasUnreadable` |
| Can't be read right now, or is damaged and can't be renamed | Throws and leaves the file in place. `isLoaded` stays false, `saveFailed` is set and nothing is saved. The next `refresh()` tries again |

## When a decision may be forgotten

A photo missing from a snapshot leaves the deck, bin, counts and undo history at once. Its saved decision stays, unless it's a
**delete mark** and one of these holds:
1. PhotoKit answered that the delete succeeded, the photo was in that batch, and a snapshot read afterwards doesn't have it.
2. The app has full access and the snapshot isn't empty. The photo was then deleted elsewhere or hidden.

Rule 2 stops a photo recovered from Recently Deleted from coming back already marked. It never applies with limited access,
where a missing photo may only be deselected. The empty check covers PhotoKit failing to answer. **Keep decisions are never
forgotten.** Both rules live in `ReviewSession.update`;
`PhotoLibrary` saves afterwards if `decisions` changed.

A snapshot must therefore contain every kind of item that can be marked. Whoever makes videos markable must add them to the
snapshot in the same change, or their marks get forgotten.

## Reading the library

- Fetch images only, default options, sorted by `creationDate`. That leaves out hidden photos, shared albums and photos synced
  from a computer, which can't be deleted.
- Fetching, reading changes and building the snapshot happen on one private serial queue. Results reach the main actor in the
  same order, so an older reading never replaces a newer one.
- The change observer is registered once, after access is granted. Its callback only hops to that queue. If
  `changeDetails(for:)` is nil, nothing happens. Otherwise the snapshot is rebuilt whole from `fetchResultAfterChanges`; changes
  that arrive during a rebuild share the next one. There's no incremental patching: grouping 50,000 items takes about 0.1 s in
  the background, and swipes don't cause library changes.
- Home calls `refresh()` each time the scene becomes active, which also picks up changed access. Overlapping calls are harmless.
- **No creation date:** those photos form the month `undated`, shown last as "No date".
- Months use the phone's current time zone. Travelling can move a photo to the next month, but its decision goes with it.
- **An open deck keeps its order.** New photos join at the end, so the card under someone's finger never changes. A photo that
  disappears leaves the deck.

## Deleting

`deleteMarked()`:
1. `beginDelete()` fixes the batch. It returns `[]` while a delete is running, which is what prevents a second one. `deletePhase`
   becomes `.waiting`.
2. If the last save failed, start another. Then wait for any running save. If it failed: `endDelete()`, `.idle`,
   `deleteProblem = .notSaved`. PhotoKit isn't called. Marks already on disk aren't written again, so a full iPhone can still
   delete them.
3. Fetch the batch's assets and call `performChanges` with `deleteAssets` once. If none exist any more, skip to step 5.
4. After **30 seconds** without an answer and the new reading that follows it, `deletePhase` becomes `.unanswered`. Nothing is
   cancelled.
5. On an answer, early or late, read a new snapshot. Then in one step on the main actor: `update` (with `deleted:` only if the
   answer was success, and only the photos that were found and handed to PhotoKit), `endDelete()`, `.idle`. The message
   disappears by itself.

| Answer | Shown | Marks |
|---|---|---|
| Success | The bin without the photos that are gone | Only those are removed |
| `PHPhotosError.userCancelled` | Nothing | All kept |
| Any other error, or no success | "Photos couldn't delete these", with the code | All kept |
| None after 30 s | The message below. The rest of the app works | All kept |

> **Photos hasn't answered yet.** If its question is still on screen, answer it. If not, close and reopen this app, or restart
> your iPhone. Everything you marked is saved.

While a batch is in `deleting`, its photos can't be rescued or undone, because PhotoKit may still delete them. New photos can be
marked and join the bin, but its Delete button stays off until the answer or a restart. After a restart the bin shows the marked
photos still in the library.

## Images

`images(for:pixels:fill:)` yields a quick low-quality image if there is one, then the full one, and ends. It throws if the full
image can't be loaded. It uses `.opportunistic` delivery with network access on, so iCloud-only photos download. The asset is
looked up off the main thread. Ending the stream's task cancels the request, so `.task(id: item.id)` is all a view needs.

| | Deck card | Bin cell |
|---|---|---|
| `pixels` | Card size × `displayScale` | Cell size × `displayScale` |
| `fill` | `false` | `true` |
| Preloading | The deck draws `session.deck.prefix(3)`, so the next two load behind the top card | None; `LazyVGrid` |
| When it throws | Keep the low-quality image if there is one, and say the full photo couldn't be loaded | Placeholder symbol |
| Memory | Three images at most | Set the image to nil in `onDisappear`: a lazy grid may keep the cells it made |

A photo can always be decided, whether its image is loading, failed or never arrives.

## Rules for the screens

- Call `openDeck` once, when a month is tapped on Home. Not in `onAppear`, which runs again on return from the bin and would
  clear the undo history.
- Call `decide` when the finger lifts, not after the animation, and pass the item on the card. A second tap on the same card is
  ignored.
- Keep the drag offset in the card's own `@State`. Give each month row its own view that calls `reviewedCount`, so only visible
  rows count (about 1 ms, against 11 ms for the whole library).
- States: `denied` → explanation and Settings button; `!isLoaded` → progress, or if `saveFailed` too, that the saved progress
  can't be read right now; no months → "No photos"; `limited` → a note and "Select More"; `saveFailed` once loaded → a banner
  that the latest choices aren't saved and storage may be full.

## Clean start for UI tests

The launch argument `--fresh-progress` makes `PhotoLibrary.init()` remove `progress.json` before loading. The check is inside
`#if DEBUG`, so TestFlight and App Store builds don't contain it. To test saved progress, launch with it, swipe, quit, and
launch again without it.

## Not confirmed

- That "Don't Allow" in Apple's delete dialog gives `userCancelled`. Apple's documentation doesn't say, and an old forum answer
  reports another code. The error message shows the code so a wrong guess is visible.
- What deleting a burst's main photo does to its other frames. A burst shows as its main photo plus any picked ones.
- That iOS restarts the app when photo access changes in Settings. Only developers report it; `refresh()` covers both cases.
- Speed on an iPhone. The times above are from a PC and leave out PhotoKit's own fetch.
