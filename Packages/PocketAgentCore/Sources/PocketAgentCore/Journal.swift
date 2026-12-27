import Foundation

/// One journal record: a voice or text entry, optionally with a summary title.
public struct JournalEntry: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, Codable {
        case voice, text
    }

    /// Who saved the entry. Note tools only see `.noteTool` entries.
    public enum Origin: String, Sendable, Codable {
        case journal, noteTool
    }

    public let id: UUID
    public let createdAt: Date
    public let source: Source
    public let origin: Origin
    public let body: String
    public let transcript: String?
    public let title: String?
    /// When a person last corrected the saved entry; nil when nobody has.
    public let editedAt: Date?

    public init(
        id: UUID = UUID(), createdAt: Date, source: Source, origin: Origin,
        body: String, transcript: String? = nil, title: String? = nil, editedAt: Date? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.source = source
        self.origin = origin
        self.body = body
        self.transcript = transcript
        self.title = title
        self.editedAt = editedAt
    }
}

extension JournalEntry {
    /// Ends a meeting's title until 「終了」 completes it (ADR-068).
    public static let unfinishedMeetingTitleSuffix = "（途中まで）"

    /// A meeting that is still running, or that ended without 「終了」 (the app went down). The chat never
    /// reads it, whichever model answers (ADR-069); completing it, or a title without the mark, lifts that.
    public var isUnfinishedMeeting: Bool {
        origin == .journal && source == .voice && (title?.hasSuffix(Self.unfinishedMeetingTitleSuffix) ?? false)
    }
}

/// The texts of a saved entry after a person corrected them. A blank transcript or title is stored as none.
public struct JournalEdit: Sendable, Equatable {
    public let body: String
    public let transcript: String?
    public let title: String?

    public init(body: String, transcript: String?, title: String?) {
        self.body = body
        self.transcript = Self.isBlank(transcript) ? nil : transcript
        self.title = Self.isBlank(title) ? nil : title?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An entry without a body would be an empty row in the list.
    public var isSavable: Bool { !Self.isBlank(body) }

    public func changes(_ entry: JournalEntry) -> Bool {
        self != JournalEdit(body: entry.body, transcript: entry.transcript, title: entry.title)
    }

    private static func isBlank(_ text: String?) -> Bool {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Input for `JournalStore.add`; the store assigns createdAt and, by default, id.
/// A supplied id makes retrying the same capture idempotent.
public struct NewJournalEntry: Sendable {
    public let id: UUID?
    public let source: JournalEntry.Source
    public let origin: JournalEntry.Origin
    public let body: String
    public let transcript: String?
    public let title: String?

    public init(
        source: JournalEntry.Source, origin: JournalEntry.Origin, body: String,
        transcript: String? = nil, title: String? = nil, id: UUID? = nil
    ) {
        self.id = id
        self.source = source
        self.origin = origin
        self.body = body
        self.transcript = transcript
        self.title = title
    }
}

/// Storage for journal entries. Every list is newest first.
public protocol JournalStore: Sendable {
    func add(_ entry: NewJournalEntry) async throws -> JournalEntry
    /// Adds the entry, or replaces the texts (body, transcript, title) of the stored one with the same id.
    /// A running meeting saves its progress with this, always under one id.
    func upsert(_ entry: NewJournalEntry) async throws -> JournalEntry
    func all() async throws -> [JournalEntry]
    func search(_ query: String) async throws -> [JournalEntry]
    /// Includes `interval.start`, excludes `interval.end`.
    func entries(in interval: DateInterval) async throws -> [JournalEntry]
    /// The newest `limit` entries; `limit <= 0` gives `[]`.
    func recent(limit: Int) async throws -> [JournalEntry]
    func entry(id: UUID) async throws -> JournalEntry?
    /// Replaces the body only; everything else is kept. Nil when there is no such entry.
    func update(id: UUID, body: String) async throws -> JournalEntry?
    /// A person's correction: replaces the texts and sets `editedAt`. Nil when there is no such entry.
    func edit(id: UUID, _ edit: JournalEdit) async throws -> JournalEntry?
    func delete(id: UUID) async throws -> Bool
    func deleteAll() async throws
}

public actor InMemoryJournalStore: JournalStore {
    private var stored: [JournalEntry] = []
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
    }

    public func add(_ entry: NewJournalEntry) async throws -> JournalEntry {
        if let id = entry.id, let existing = stored.first(where: { $0.id == id }) { return existing }
        let added = JournalEntry(
            id: entry.id ?? UUID(), createdAt: now(), source: entry.source, origin: entry.origin, body: entry.body,
            transcript: entry.transcript, title: entry.title
        )
        stored.append(added)
        return added
    }

    public func upsert(_ entry: NewJournalEntry) async throws -> JournalEntry {
        guard let id = entry.id, let index = stored.firstIndex(where: { $0.id == id }) else {
            return try await add(entry)
        }
        let old = stored[index]
        let updated = JournalEntry(
            id: old.id, createdAt: old.createdAt, source: old.source, origin: old.origin,
            body: entry.body, transcript: entry.transcript, title: entry.title, editedAt: old.editedAt)
        stored[index] = updated
        return updated
    }

    public func all() async throws -> [JournalEntry] { newestFirst(stored) }

    public func search(_ query: String) async throws -> [JournalEntry] {
        newestFirst(stored.filter {
            NoteSearch.matches($0.body + "\n" + ($0.title ?? "") + "\n" + ($0.transcript ?? ""), query: query)
        })
    }

    public func entries(in interval: DateInterval) async throws -> [JournalEntry] {
        newestFirst(stored.filter { $0.createdAt >= interval.start && $0.createdAt < interval.end })
    }

    public func recent(limit: Int) async throws -> [JournalEntry] {
        guard limit > 0 else { return [] }
        return Array(newestFirst(stored).prefix(limit))
    }

    public func entry(id: UUID) async throws -> JournalEntry? {
        stored.first { $0.id == id }
    }

    public func update(id: UUID, body: String) async throws -> JournalEntry? {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { return nil }
        let old = stored[index]
        let updated = JournalEntry(
            id: old.id, createdAt: old.createdAt, source: old.source, origin: old.origin,
            body: body, transcript: old.transcript, title: old.title, editedAt: old.editedAt)
        stored[index] = updated
        return updated
    }

    public func edit(id: UUID, _ edit: JournalEdit) async throws -> JournalEntry? {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { return nil }
        let old = stored[index]
        let updated = JournalEntry(
            id: old.id, createdAt: old.createdAt, source: old.source, origin: old.origin,
            body: edit.body, transcript: edit.transcript, title: edit.title, editedAt: now())
        stored[index] = updated
        return updated
    }

    public func delete(id: UUID) async throws -> Bool {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { return false }
        stored.remove(at: index)
        return true
    }

    public func deleteAll() async throws {
        stored.removeAll()
    }

    /// Ties on createdAt keep the later-added entry first.
    private func newestFirst(_ list: [JournalEntry]) -> [JournalEntry] {
        list.enumerated()
            .sorted { ($0.element.createdAt, $0.offset) > ($1.element.createdAt, $1.offset) }
            .map(\.element)
    }
}

/// The `NoteStore` view of a journal, used by the Claude chat's note tools.
/// Its `NoteStore` methods only see entries those tools saved (`.noteTool`); its
/// `MemoryReading` side also exposes journal entries, read-only and without unfinished meetings.
public struct JournalNoteStore: NoteStore, MemoryReading {
    private let journal: any JournalStore

    public init(journal: any JournalStore) {
        self.journal = journal
    }

    public func add(_ text: String) async throws -> Note {
        let entry = try await journal.add(NewJournalEntry(source: .text, origin: .noteTool, body: text))
        return Self.note(from: entry)
    }

    public func all() async throws -> [Note] {
        try await journal.all().filter(Self.isNoteTool).map(Self.note(from:))
    }

    public func search(_ query: String) async throws -> [Note] {
        try await journal.search(query).filter(Self.isNoteTool).map(Self.note(from:))
    }

    public func note(id: UUID) async throws -> Note? {
        guard let entry = try await journal.entry(id: id), Self.isNoteTool(entry) else { return nil }
        return Self.note(from: entry)
    }

    public func update(id: UUID, text: String) async throws -> Note? {
        guard try await note(id: id) != nil else { return nil }
        return try await journal.update(id: id, body: text).map(Self.note(from:))
    }

    public func allMemory() async throws -> [MemoryItem] {
        try await journal.all().filter { !$0.isUnfinishedMeeting }.map(Self.item(from:))
    }

    public func searchMemory(_ query: String) async throws -> [MemoryItem] {
        try await journal.search(query).filter { !$0.isUnfinishedMeeting }.map(Self.item(from:))
    }

    public func delete(id: UUID) async throws -> Bool {
        guard try await note(id: id) != nil else { return false }
        return try await journal.delete(id: id)
    }

    public func deleteAll() async throws {
        for entry in try await journal.all() where Self.isNoteTool(entry) {
            _ = try await journal.delete(id: entry.id)
        }
    }

    private static func isNoteTool(_ entry: JournalEntry) -> Bool { entry.origin == .noteTool }

    private static func item(from entry: JournalEntry) -> MemoryItem {
        MemoryItem(
            id: entry.id, kind: isNoteTool(entry) ? .note : .journal, createdAt: entry.createdAt,
            title: entry.title, text: entry.body)
    }

    private static func note(from entry: JournalEntry) -> Note {
        Note(id: entry.id, text: entry.body, createdAt: entry.createdAt)
    }
}
