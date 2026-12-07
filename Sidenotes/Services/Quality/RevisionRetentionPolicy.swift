import Foundation

/// La politique distingue le cache local d'un fichier cloud partagé.
enum RevisionRetentionPolicy {
    static let minimumAge: TimeInterval = 30 * 86_400
    static let interval: TimeInterval = 7 * 86_400
    static let maxActions = 128

    static func oldEnough(modified: Date, now: Date) -> Bool {
        now.timeIntervalSince(modified) >= minimumAge
    }

    static func removableLocal(modified: Date, firstUnreferenced: Date?, now: Date) -> Bool {
        guard let firstUnreferenced else { return false }
        return oldEnough(modified: modified, now: now)
            && now.timeIntervalSince(firstUnreferenced) >= minimumAge
    }

    static func evictableCloud(uploaded: Bool, uploading: Bool, conflict: Bool, current: Bool) -> Bool {
        uploaded && !uploading && !conflict && current
    }
}
