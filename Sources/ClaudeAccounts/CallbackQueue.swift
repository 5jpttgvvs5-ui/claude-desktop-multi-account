import Foundation

struct PendingCallback: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let receivedAt: Date

    init(url: URL, receivedAt: Date = Date(), id: UUID = UUID()) {
        self.id = id
        self.url = url
        self.receivedAt = receivedAt
    }

    static func == (lhs: PendingCallback, rhs: PendingCallback) -> Bool { lhs.id == rhs.id }
}

/// An in-memory FIFO. Callback URLs are intentionally never serialized.
struct CallbackQueue {
    enum EnqueueResult { case added, duplicate, full, notClaudeURL }

    private(set) var items: [PendingCallback] = []
    let capacity: Int
    let lifetime: TimeInterval

    init(capacity: Int = 8, lifetime: TimeInterval = 300) {
        self.capacity = capacity
        self.lifetime = lifetime
    }

    mutating func enqueue(_ url: URL, now: Date = Date(), preservingFirst: Bool = false) -> EnqueueResult {
        guard url.scheme?.lowercased() == "claude" else { return .notClaudeURL }
        expire(now: now, preservingFirst: preservingFirst)
        guard !items.contains(where: { $0.url == url }) else { return .duplicate }
        guard items.count < capacity else { return .full }
        items.append(PendingCallback(url: url, receivedAt: now))
        return .added
    }

    mutating func expire(now: Date = Date(), preservingFirst: Bool = false) {
        let cutoff = now.addingTimeInterval(-lifetime)
        if preservingFirst, !items.isEmpty {
            let first = items.removeFirst()
            items.removeAll { $0.receivedAt < cutoff }
            items.insert(first, at: 0)
        } else {
            items.removeAll { $0.receivedAt < cutoff }
        }
    }

    mutating func removeFirst() {
        guard !items.isEmpty else { return }
        items.removeFirst()
    }

    mutating func removeFirst(if id: UUID) {
        guard items.first?.id == id else { return }
        items.removeFirst()
    }
}
