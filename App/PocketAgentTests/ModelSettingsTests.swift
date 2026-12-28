import Foundation
import PocketAgentCore
import Testing
@testable import PocketAgent

@MainActor
struct ModelSettingsTests {
    private func makeDefaults() -> UserDefaults {
        let name = "ModelSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // User decision 2026-10-21: the app starts on the downloaded model.
    @Test func defaultChoiceIsDownloadedModel() {
        let settings = ModelSettings(defaults: makeDefaults())

        #expect(settings.choice == .mlxLocal)
        #expect(settings.claudeModel == "claude-sonnet-5-5")
    }

    @Test func unknownRawValueFallsBackToDownloadedModel() {
        let defaults = makeDefaults()
        defaults.set("removedModel", forKey: "pocketagent.modelChoice")

        #expect(ModelSettings(defaults: defaults).choice == .mlxLocal)
    }

    @Test func migrationSwitchesClaudeWithoutKey() {
        let defaults = makeDefaults()
        defaults.set("claude", forKey: "pocketagent.modelChoice")
        let settings = ModelSettings(defaults: defaults)
        #expect(settings.choice == .claude)

        settings.migrateDefaultModelIfNeeded(credentials: SpyCredentialStore(key: nil))

        #expect(settings.choice == .mlxLocal)
        #expect(ModelSettings(defaults: defaults).choice == .mlxLocal)
    }

    // Nothing saved used to mean Claude (the old default): with a key, Claude is kept and saved.
    @Test func migrationKeepsClaudeForUnsetChoiceWithKey() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)
        let credentials = SpyCredentialStore(key: "test-key")

        settings.migrateDefaultModelIfNeeded(credentials: credentials)

        #expect(settings.choice == .claude)
        #expect(defaults.string(forKey: "pocketagent.modelChoice") == "claude")
        #expect(ModelSettings(defaults: defaults).choice == .claude)
        #expect(credentials.reads == 1)
    }

    @Test func freshInstallLandsOnDownloadedModel() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)

        settings.migrateDefaultModelIfNeeded(credentials: SpyCredentialStore(key: nil))

        #expect(settings.choice == .mlxLocal)
        #expect(ModelSettings(defaults: defaults).choice == .mlxLocal)
    }

    @Test func migrationKeepsClaudeWithKey() {
        let defaults = makeDefaults()
        defaults.set("claude", forKey: "pocketagent.modelChoice")
        let settings = ModelSettings(defaults: defaults)
        let credentials = SpyCredentialStore(key: "test-key")

        settings.migrateDefaultModelIfNeeded(credentials: credentials)

        #expect(settings.choice == .claude)
        #expect(credentials.reads == 1)
    }

    @Test func migrationKeyReadFailureRetriesNextLaunch() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)

        settings.migrateDefaultModelIfNeeded(credentials: ThrowingCredentialStore())

        // Flag unset and nothing persisted; the in-memory default is the on-device model.
        #expect(settings.choice == .mlxLocal)
        #expect(defaults.string(forKey: "pocketagent.modelChoice") == nil)
        #expect(!defaults.bool(forKey: "pocketagent.defaultModelMigrated"))

        let retry = SpyCredentialStore(key: "test-key")
        ModelSettings(defaults: defaults).migrateDefaultModelIfNeeded(credentials: retry)
        #expect(retry.reads == 1)
        #expect(defaults.bool(forKey: "pocketagent.defaultModelMigrated"))
    }

    @Test func migrationRunsOnce() throws {
        let defaults = makeDefaults()
        defaults.set("claude", forKey: "pocketagent.modelChoice")
        let credentials = SpyCredentialStore(key: "test-key")
        ModelSettings(defaults: defaults).migrateDefaultModelIfNeeded(credentials: credentials)

        // The key is removed and Claude chosen again later: the migration never runs again.
        try credentials.deleteAPIKey()
        let later = ModelSettings(defaults: defaults)
        later.migrateDefaultModelIfNeeded(credentials: credentials)

        #expect(later.choice == .claude)
        #expect(credentials.reads == 1)
    }

    @Test func migrationLeavesOtherChoicesWithoutReadingKey() {
        let defaults = makeDefaults()
        defaults.set("appleLocal", forKey: "pocketagent.modelChoice")
        let settings = ModelSettings(defaults: defaults)
        let credentials = SpyCredentialStore(key: nil)

        settings.migrateDefaultModelIfNeeded(credentials: credentials)

        #expect(settings.choice == .appleLocal)
        #expect(credentials.reads == 0)
    }

    @Test func choiceAndModelPersist() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)

        settings.choice = .appleLocal
        settings.claudeModel = "claude-opus-5-5"
        let reloaded = ModelSettings(defaults: defaults)

        #expect(reloaded.choice == .appleLocal)
        #expect(reloaded.claudeModel == "claude-opus-5-5")
    }

    // Owner decision (ADR-067): replies are read aloud unless switched off.
    @Test func readAloudDefaultsToOnWithYamato() {
        let settings = ModelSettings(defaults: makeDefaults())

        #expect(settings.readsReplies)
        #expect(settings.readAloudVoice == .yamato)
    }

    @Test func readAloudSettingsPersist() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)

        settings.readsReplies = false
        settings.readAloudVoice = .mio
        let reloaded = ModelSettings(defaults: defaults)

        #expect(!reloaded.readsReplies)
        #expect(reloaded.readAloudVoice == .mio)
    }

    @Test func unknownVoiceFallsBackToYamato() {
        let defaults = makeDefaults()
        defaults.set("removedVoice", forKey: "pocketagent.readAloudVoice")

        #expect(ModelSettings(defaults: defaults).readAloudVoice == .yamato)
    }

    // The API key must never live in UserDefaults.
    @Test func nothingKeyLikeIsWrittenToDefaults() {
        let defaults = makeDefaults()
        let settings = ModelSettings(defaults: defaults)
        settings.choice = .claude
        settings.migrateDefaultModelIfNeeded(credentials: SpyCredentialStore(key: "test-key"))

        let stored = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("pocketagent.") }
        #expect(Set(stored).isSubset(of: [
            "pocketagent.modelChoice", "pocketagent.claudeModel", "pocketagent.defaultModelMigrated"
        ]))
    }
}

private struct ThrowingCredentialStore: CredentialStore {
    struct Failure: Error {}
    func readAPIKey() throws -> String? { throw Failure() }
    func saveAPIKey(_ apiKey: String) throws { throw Failure() }
    func deleteAPIKey() throws { throw Failure() }
}
