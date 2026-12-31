/// What you chose for a photo or video. The raw values are written to disk, so renaming one loses saved progress.
public enum Decision: String, Codable, Sendable {
    case keep
    case delete
}
