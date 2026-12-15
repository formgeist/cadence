import Foundation

/// Edits made on this device that the Mac hasn't answered yet.
///
/// A change made while the Mac is asleep or out of reach is not lost: it
/// waits here, in a file that survives a relaunch, and goes to the Mac the
/// next time `send(using:)` finds it there. An edit leaves the queue only
/// when the Mac has answered it, applied or refused. A network failure keeps
/// it. The Mac keeps every answer under the edit's id, so an edit whose
/// answer was lost on the way back is sent again and changes nothing twice.
///
/// **Versions.** Each edit remembers `seen`: the version of its item when
/// the edit was made (its `base`, for an edit that carries one), or
/// `RemoteEditQueue.unknownVersion` for an item created on this device that
/// the Mac hasn't confirmed. When the Mac applies an edit and answers with
/// the item's new version, the edits queued after it on the same item, made
/// against the same version, move on to the new one. That is what lets
/// several edits to one playlist wait together without the second being
/// refused as stale because of the first.
///
/// One queue per paired Mac. Forgetting the Mac deletes its file.
public actor RemoteEditQueue {

    /// The version of an item made on this device and not yet confirmed.
    public static let unknownVersion: Int64 = -1

    /// The most edits the Mac takes in one request.
    static let batchLimit = 100

    public struct Pending: Codable, Sendable, Equatable {
        public var edit: RemoteEdit
        /// The version of the edit's item this device saw when making it.
        public var seen: Int64?
    }

    /// What one `send(using:)` achieved.
    public struct Report: Sendable, Equatable {
        /// Applied edits, in the order sent.
        public var applied: [RemoteEdit] = []
        /// Edits the Mac refused, with its answer. They are gone from the
        /// queue: the device reads the Mac's version instead.
        public var refused: [Refusal] = []
        /// The newest version the Mac reported for each item an applied edit
        /// changed, by wire id.
        public var versions: [String: Int64] = [:]

        public var isEmpty: Bool { applied.isEmpty && refused.isEmpty }

        public init() {}
    }

    public struct Refusal: Sendable, Equatable {
        public var edit: RemoteEdit
        public var answer: RemoteEditAnswer

        public init(edit: RemoteEdit, answer: RemoteEditAnswer) {
            self.edit = edit
            self.answer = answer
        }
    }

    private let file: URL?
    private var queue: [Pending]
    private var sending: Task<Report, Error>?
    /// For each item, the versions this device's applied edits moved it on
    /// from, and the version it is at since. An edit made against one of
    /// those, because the device hadn't heard the answer yet, is made
    /// against the newest instead.
    private var movedOn: [String: [Int64: Int64]] = [:]
    private var countWatchers: [UUID: AsyncStream<Int>.Continuation] = [:]

    /// - Parameter file: Where the queue is kept. Nil keeps it in memory
    ///   only, for previews and tests.
    public init(file: URL?) {
        self.file = file
        queue = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? []
    }

    /// The edits still waiting, oldest first.
    public var pending: [Pending] { queue }

    public var count: Int { queue.count }

    /// The number waiting now, and again each time the queue changes, in
    /// order, for a screen that says how many changes wait.
    public func counts() -> AsyncStream<Int> {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self,
                                                            bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        countWatchers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.stopWatching(id) }
        }
        continuation.yield(queue.count)
        return stream
    }

    private func stopWatching(_ id: UUID) { countWatchers[id] = nil }

    public func enqueue(_ edit: RemoteEdit, seen: Int64?) {
        var pending = Pending(edit: edit, seen: seen)
        if let seen, let newest = movedOn[edit.subject]?[seen] {
            pending.seen = newest
            if edit.base != nil { pending.edit = edit.rebased(on: newest) }
        }
        queue.append(pending)
        save()
    }

    /// Drops every waiting edit, for a device the Mac will not take them
    /// from.
    public func discardAll() {
        queue.removeAll()
        save()
    }

    /// Sends what is waiting, a batch at a time, until the queue is empty or
    /// the Mac can't be reached. A send already under way is joined rather
    /// than started twice.
    ///
    /// Returns what happened even when the Mac stopped answering part way.
    /// Throws `.editsNotAllowed` when the Mac refuses this device's edits,
    /// `.newerServerNeeded` from a Mac too old for them, and any other
    /// failure that isn't the Mac being away; the edits stay queued.
    public func send(using client: RemoteLibraryClient) async throws -> Report {
        if let sending { return try await sending.value }
        let task = Task { try await self.sendAll(using: client) }
        sending = task
        defer { sending = nil }
        return try await task.value
    }

    private func sendAll(using client: RemoteLibraryClient) async throws -> Report {
        var report = Report()
        while !queue.isEmpty {
            let batch = nextBatch()
            let answers: [RemoteEditAnswer]
            do {
                answers = try await client.applyEdits(batch.map(\.edit))
            } catch let error as RemoteError where error.isAbsence {
                return report
            } catch RemoteError.server(code: 10, let message) {
                // The Mac refused the batch as a whole, which no amount of
                // sending it again will change. It is dropped, so the edits
                // behind it are not stuck forever.
                for pending in batch {
                    remove(pending.edit.id)
                    report.refused.append(Refusal(edit: pending.edit, answer: RemoteEditAnswer(
                        id: pending.edit.id.uuidString.lowercased(), status: .invalid, message: message)))
                }
                continue
            }
            guard answers.count == batch.count,
                  zip(answers, batch).allSatisfy({ $0.id == $1.edit.id.uuidString.lowercased() })
            else { throw RemoteError.invalidResponse }
            for (pending, answer) in zip(batch, answers) {
                // As it stands now: an earlier answer in this batch may have
                // moved it on.
                let seen = queue.first { $0.edit.id == pending.edit.id }?.seen ?? pending.seen
                remove(pending.edit.id)
                switch answer.status {
                case .applied:
                    report.applied.append(pending.edit)
                    if let version = answer.version {
                        report.versions[pending.edit.subject] = version
                        advance(pending.edit.subject, from: seen, to: version)
                    }
                case .stale, .notFound, .invalid:
                    report.refused.append(Refusal(edit: pending.edit, answer: answer))
                }
            }
        }
        return report
    }

    /// The next edits to send: as many as the Mac takes, stopping before an
    /// edit that checks a version on an item an earlier edit in the batch
    /// changes. That one waits for the answer, which says what the version
    /// has become.
    private func nextBatch() -> [Pending] {
        var batch: [Pending] = []
        var touched = Set<String>()
        for pending in queue.prefix(Self.batchLimit) {
            let subject = pending.edit.subject
            if pending.edit.base != nil, touched.contains(subject) { break }
            batch.append(pending)
            touched.insert(subject)
        }
        return batch
    }

    /// The edits after an applied one on the same item, made against the
    /// same version, now stand on the version it made.
    private func advance(_ subject: String, from seen: Int64?, to version: Int64) {
        if let seen, seen != version {
            var moves = movedOn[subject, default: [:]]
            for (from, to) in moves where to == seen { moves[from] = version }
            moves[seen] = version
            movedOn[subject] = moves
        }
        for index in queue.indices where queue[index].edit.subject == subject && queue[index].seen == seen {
            queue[index].seen = version
            if queue[index].edit.base != nil {
                queue[index].edit = queue[index].edit.rebased(on: version)
            }
        }
        save()
    }

    private func remove(_ id: UUID) {
        queue.removeAll { $0.edit.id == id }
        save()
    }

    /// Written whole and atomically, so a crash leaves the old queue or the
    /// new one. A failure to write keeps the queue in memory: the edits
    /// still go when the Mac answers, and are only at risk from a relaunch.
    private func save() {
        for watcher in countWatchers.values { watcher.yield(queue.count) }
        guard let file else { return }
        if queue.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(queue) { try? data.write(to: file, options: .atomic) }
    }
}
