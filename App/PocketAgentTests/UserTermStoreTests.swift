import Foundation
import PocketAgentCore
import SwiftData
import Testing
@testable import PocketAgent

@MainActor
struct UserTermStoreTests {
    private func location() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "terms-\(UUID()).json")
    }

    private func term(_ wrong: String, _ right: String) throws -> UserTerm {
        try #require(UserTerm(misrecognition: wrong, correction: right))
    }

    @Test func taughtWordsSurviveARelaunchAndCanBeDeleted() throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = UserTermStore(fileURL: url)
        #expect(store.terms.isEmpty)
        #expect(!store.loadFailed)
        let width = try term("先幅計", "線幅計")
        let name = try term("佐時", "佐事")
        try store.remember(width)
        try store.remember(name)

        let relaunched = UserTermStore(fileURL: url)
        #expect(relaunched.terms == [name, width])
        try relaunched.forget(name)
        #expect(relaunched.terms == [width])
        #expect(UserTermStore(fileURL: url).terms == [width])
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func anUnreadableFileIsNeverOverwritten() throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let damaged = Data("{invalid".utf8)
        try damaged.write(to: url)
        let store = UserTermStore(fileURL: url)
        #expect(store.loadFailed)
        #expect(store.currentTerms().isEmpty)
        let name = try term("佐時", "佐事")
        #expect(throws: (any Error).self) { try store.remember(name) }
        #expect(try Data(contentsOf: url) == damaged)

        try store.clear()
        #expect(!store.loadFailed)
        try store.remember(name)
        #expect(UserTermStore(fileURL: url).terms == [name])
    }

    /// Edit → teach → the next recording is corrected → delete → it is not any more.
    @Test func aWordTaughtFromAnEditCorrectsLaterRecordings() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let terms = UserTermStore(fileURL: url)
        let journal = InMemoryJournalStore()
        let saved = try await journal.add(NewJournalEntry(source: .voice, origin: .journal, body: "佐時さんに連絡"))
        let edited = try #require(try await journal.edit(
            id: saved.id, JournalEdit(body: "佐事さんに連絡", transcript: nil, title: nil)))
        let offered = UserTermSuggester.suggestions(before: saved, after: edited)
        #expect(offered.count == 1)
        let taught = try #require(offered.first)
        try terms.remember(taught)

        let next = SpeechCapture.correctFinalText("明日は佐時さんと会議です", userTerms: terms.currentTerms())
        #expect(next.text == "明日は佐事さんと会議です")
        #expect(next.totalCount == 1)

        try terms.forget(taught)
        let after = SpeechCapture.correctFinalText("明日は佐時さんと会議です", userTerms: terms.currentTerms())
        #expect(after.text == "明日は佐時さんと会議です")
    }

    @Test func eraseAllRemovesTaughtWords() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "terms-reset-\(UUID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let container = try AppModelContainer.make(inMemory: true)
        let terms = UserTermStore(fileURL: base.appending(path: "terms.json"))
        try terms.remember(try term("佐時", "佐事"))
        try await DataReset.eraseAll(
            context: container.mainContext, journal: SwiftDataJournalStore(modelContainer: container),
            credentials: SpyCredentialStore(key: "test-key"), githubToken: SpyCredentialStore(key: "test-token-123"),
            measurementLog: MeasurementLog(fileURL: base.appending(path: "log")),
            drafts: JournalDraftStore(fileURL: base.appending(path: "draft")), userTerms: terms)
        #expect(terms.terms.isEmpty)
        #expect(UserTermStore(fileURL: base.appending(path: "terms.json")).terms.isEmpty)
    }
}
