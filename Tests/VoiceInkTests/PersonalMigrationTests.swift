import Foundation
import Security
import Testing
@testable import VoiceInk

private final class InMemoryKeychainStore: KeychainStore {
    struct EntryKey: Hashable {
        let service: String
        let account: String
    }

    var items: [EntryKey: Data] = [:]
    var forcedCopyStatusByService: [String: OSStatus] = [:]
    var forcedAddStatusByService: [String: OSStatus] = [:]
    var forcedDeleteStatusByService: [String: OSStatus] = [:]

    private func extractKey(from dict: [String: Any]) -> EntryKey? {
        guard let service = dict[kSecAttrService as String] as? String,
              let account = dict[kSecAttrAccount as String] as? String
        else {
            return nil
        }
        return EntryKey(service: service, account: account)
    }

    func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        guard let dict = query as? [String: Any], let key = extractKey(from: dict) else {
            return errSecParam
        }
        if let forced = forcedCopyStatusByService[key.service] {
            return forced
        }
        guard let data = items[key] else {
            return errSecItemNotFound
        }
        if let returnData = dict[kSecReturnData as String] as? Bool, returnData, let result {
            result.pointee = data as CFData
        }
        return errSecSuccess
    }

    func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        guard let dict = attributes as? [String: Any],
              let key = extractKey(from: dict),
              let data = dict[kSecValueData as String] as? Data
        else {
            return errSecParam
        }
        if let forced = forcedAddStatusByService[key.service] {
            return forced
        }
        if items[key] != nil {
            return errSecDuplicateItem
        }
        items[key] = data
        return errSecSuccess
    }

    func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        guard let dict = query as? [String: Any],
              let key = extractKey(from: dict),
              let attrs = attributesToUpdate as? [String: Any],
              let data = attrs[kSecValueData as String] as? Data
        else {
            return errSecParam
        }
        guard items[key] != nil else {
            return errSecItemNotFound
        }
        items[key] = data
        return errSecSuccess
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        guard let dict = query as? [String: Any], let key = extractKey(from: dict) else {
            return errSecParam
        }
        if let forced = forcedDeleteStatusByService[key.service] {
            return forced
        }
        guard items.removeValue(forKey: key) != nil else {
            return errSecItemNotFound
        }
        return errSecSuccess
    }
}

struct PersonalMigrationTests {
    private func makeKeychainService(store: InMemoryKeychainStore) -> KeychainService {
        let suiteName = "sh.trav.voiceink.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return KeychainService(
            store: store,
            service: KeychainService.localServiceName,
            legacyService: KeychainService.legacyLocalServiceName,
            defaults: defaults,
            useDataProtectionKeychain: false
        )
    }

    @Test func keychainMigratesLegacyItemAndRemovesOldCopy() {
        let store = InMemoryKeychainStore()
        let legacyKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.legacyLocalServiceName,
            account: "openai-key"
        )
        let primaryKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.localServiceName,
            account: "openai-key"
        )
        store.items[legacyKey] = Data("secret-legacy".utf8)

        let service = makeKeychainService(store: store)
        #expect(service.exists(forKey: "openai-key") == true)

        let readResult = service.readString(forKey: "openai-key")
        guard case .value(let value) = readResult else {
            Issue.record("Expected migrated value")
            return
        }
        #expect(value == "secret-legacy")
        #expect(store.items[primaryKey] == Data("secret-legacy".utf8))
        #expect(store.items[legacyKey] == nil)
    }

    @Test func keychainDoesNotOverwriteNewerPrimaryCredential() {
        let store = InMemoryKeychainStore()
        let legacyKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.legacyLocalServiceName,
            account: "anthropic-key"
        )
        let primaryKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.localServiceName,
            account: "anthropic-key"
        )
        store.items[legacyKey] = Data("old-value".utf8)
        store.items[primaryKey] = Data("new-value".utf8)

        let service = makeKeychainService(store: store)
        #expect(service.getString(forKey: "anthropic-key") == "new-value")
        #expect(store.items[primaryKey] == Data("new-value".utf8))
    }

    @Test func keychainPreservesLegacyItemWhenMigrationAddFails() {
        let store = InMemoryKeychainStore()
        let legacyKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.legacyLocalServiceName,
            account: "groq-key"
        )
        let primaryKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.localServiceName,
            account: "groq-key"
        )
        store.items[legacyKey] = Data("groq-secret".utf8)
        store.forcedAddStatusByService[KeychainService.localServiceName] = errSecInteractionNotAllowed

        let service = makeKeychainService(store: store)
        let readResult = service.readString(forKey: "groq-key")
        guard case .value(let value) = readResult else {
            Issue.record("Expected value from legacy fallback when primary add fails")
            return
        }
        #expect(value == "groq-secret")
        #expect(store.items[primaryKey] == nil)
        #expect(store.items[legacyKey] == Data("groq-secret".utf8))
    }

    @Test func keychainPreservesLockedAndDeniedErrors() {
        let store = InMemoryKeychainStore()
        store.forcedCopyStatusByService[KeychainService.localServiceName] = errSecInteractionNotAllowed

        let service = makeKeychainService(store: store)
        if case .unavailable(let status) = service.readData(forKey: "locked-key") {
            #expect(status == errSecInteractionNotAllowed)
        } else {
            Issue.record("Expected .unavailable(errSecInteractionNotAllowed)")
        }
        #expect(service.exists(forKey: "locked-key") == nil)

        // Primary not found, legacy denied -> must surface legacy error
        store.forcedCopyStatusByService.removeAll()
        store.forcedCopyStatusByService[KeychainService.legacyLocalServiceName] = errSecAuthFailed
        if case .unavailable(let status) = service.readData(forKey: "denied-key") {
            #expect(status == errSecAuthFailed)
        } else {
            Issue.record("Expected .unavailable(errSecAuthFailed)")
        }
        #expect(service.exists(forKey: "denied-key") == nil)
    }

    @Test func keychainDeleteRemovesBothPrimaryAndLegacyAndPreventsResurrection() {
        let store = InMemoryKeychainStore()
        let legacyKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.legacyLocalServiceName,
            account: "deepgram-key"
        )
        let primaryKey = InMemoryKeychainStore.EntryKey(
            service: KeychainService.localServiceName,
            account: "deepgram-key"
        )
        store.items[legacyKey] = Data("old".utf8)
        store.items[primaryKey] = Data("new".utf8)

        let service = makeKeychainService(store: store)
        #expect(service.delete(forKey: "deepgram-key") == true)
        #expect(store.items[primaryKey] == nil)
        #expect(store.items[legacyKey] == nil)
        #expect(service.exists(forKey: "deepgram-key") == false)
        if case .notFound = service.readData(forKey: "deepgram-key") {
            // expected
        } else {
            Issue.record("Deleted key must not resurrect")
        }
    }

    @Test func preferencesMigrationCopiesMissingKeysWithoutOverwritingAndIsIdempotent() {
        let legacySuite = "sh.trav.voiceink.tests.legacy.\(UUID().uuidString)"
        let targetSuite = "sh.trav.voiceink.tests.target.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        let targetDefaults = UserDefaults(suiteName: targetSuite)!
        defer {
            legacyDefaults.removePersistentDomain(forName: legacySuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        legacyDefaults.set("legacy-model", forKey: "currentTranscriptionModel")
        legacyDefaults.set(true, forKey: "enableAnnouncements")
        targetDefaults.set("new-model", forKey: "currentTranscriptionModel")

        let firstRun = PersonalPreferencesMigration.migrateIfNeeded(
            targetDefaults: targetDefaults,
            legacyDomainName: legacySuite,
            targetDomainName: targetSuite
        )
        #expect(firstRun == true)
        #expect(targetDefaults.string(forKey: "currentTranscriptionModel") == "new-model")
        #expect(targetDefaults.bool(forKey: "enableAnnouncements") == true)

        // Modify after migration; second run must be a no-op
        targetDefaults.set(false, forKey: "enableAnnouncements")
        let secondRun = PersonalPreferencesMigration.migrateIfNeeded(
            targetDefaults: targetDefaults,
            legacyDomainName: legacySuite,
            targetDomainName: targetSuite
        )
        #expect(secondRun == false)
        #expect(targetDefaults.bool(forKey: "enableAnnouncements") == false)
    }
}
