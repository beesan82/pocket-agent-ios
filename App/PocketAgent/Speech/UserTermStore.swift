import Foundation
import Observation
import PocketAgentCore

/// The words the user taught by correcting records (ADR-068): one small file on this device, outside
/// backups. Nothing here is logged.
@MainActor
@Observable
final class UserTermStore {
    /// The one dictionary of the app: every recording reads it, the record screens write it.
    static let shared = UserTermStore()
    static let writeFailedText = "辞書を保存できませんでした。もう一度お試しください。"
    static let loadFailedText = "辞書を読み込めませんでした。"

    enum StoreError: Error {
        case unreadable
    }

    /// Newest first.
    private(set) var terms: [UserTerm] = []
    /// The file exists but could not be read: the device is locked, or the file is damaged.
    private(set) var loadFailed = false
    @ObservationIgnored private let fileURL: URL

    init(fileURL: URL = URL.applicationSupportDirectory.appending(path: "user-terms.json")) {
        self.fileURL = fileURL
        load()
    }

    /// For a recording: tries once more when the file could not be read before.
    func currentTerms() -> [UserTerm] {
        if loadFailed { load() }
        return terms
    }

    func remember(_ term: UserTerm) throws {
        let current = try readableTerms()
        try write(UserTerm.adding(term, to: current))
    }

    func forget(_ term: UserTerm) throws {
        let current = try readableTerms()
        try write(current.filter { $0 != term })
    }

    /// Works on an unreadable file too; it is the way out of a damaged one.
    func clear() throws {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch {
            guard Self.isMissing(error) else { throw error }
        }
        terms = []
        loadFailed = false
    }

    /// An unreadable file is never overwritten: its words would be lost.
    private func readableTerms() throws -> [UserTerm] {
        let current = currentTerms()
        guard !loadFailed else { throw StoreError.unreadable }
        return current
    }

    private func load() {
        do {
            terms = try JSONDecoder().decode([UserTerm].self, from: Data(contentsOf: fileURL))
            loadFailed = false
        } catch {
            loadFailed = !Self.isMissing(error)
        }
    }

    private func write(_ new: [UserTerm]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(new)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        terms = new
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private static func isMissing(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain
            && (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError)
    }
}
