import Foundation
import Security
import os

/// Abstraction over Security.framework Keychain operations for deterministic testing.
protocol KeychainStore {
    func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus
    func delete(_ query: CFDictionary) -> OSStatus
}

struct SecurityKeychainStore: KeychainStore {
    func copyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        SecItemCopyMatching(query, result)
    }

    func add(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
        SecItemAdd(attributes, result)
    }

    func update(_ query: CFDictionary, _ attributesToUpdate: CFDictionary) -> OSStatus {
        SecItemUpdate(query, attributesToUpdate)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        SecItemDelete(query)
    }
}

/// Stores production credentials in the Data Protection Keychain and local-build credentials in a separate, non-syncing login Keychain namespace.
final class KeychainService {
    static let shared = KeychainService()

    static let localServiceName = "sh.trav.voiceink"
    static let legacyLocalServiceName = "com.prakashjoshipax.VoiceInk.Local"

    enum Accessibility {
        case afterFirstUnlockThisDeviceOnly

        fileprivate var value: CFString {
            switch self {
            case .afterFirstUnlockThisDeviceOnly:
                return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
        }
    }

    enum ReadResult<Value> {
        case value(Value)
        case notFound
        case unavailable(OSStatus)
    }

    private let logger = Logger(subsystem: "sh.trav.voiceink", category: "KeychainService")
    private let store: KeychainStore
    private let service: String
    private let legacyService: String?
    private let defaults: UserDefaults
    private let legacyLocalPrefix = "LocalKeychain_"
    private let useDataProtectionKeychain: Bool

    #if LOCAL_BUILD
        private static let defaultService = localServiceName
        private static let defaultLegacyService: String? = legacyLocalServiceName
        private static let defaultUseDataProtectionKeychain = false
    #else
        private static let defaultService = "com.prakashjoshipax.VoiceInk"
        private static let defaultLegacyService: String? = nil
        private static let defaultUseDataProtectionKeychain = true
    #endif

    init(
        store: KeychainStore = SecurityKeychainStore(),
        service: String = KeychainService.defaultService,
        legacyService: String? = KeychainService.defaultLegacyService,
        defaults: UserDefaults = .standard,
        useDataProtectionKeychain: Bool = KeychainService.defaultUseDataProtectionKeychain
    ) {
        self.store = store
        self.service = service
        self.legacyService = legacyService
        self.defaults = defaults
        self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    // MARK: - Public API

    /// Saves a string value to Keychain.
    @discardableResult
    func save(
        _ value: String,
        forKey key: String,
        syncable: Bool = true,
        accessibility: Accessibility? = nil
    ) -> Bool {
        guard let data = value.data(using: .utf8) else {
            logger.error("Failed to convert value to data for key: \(key, privacy: .public)")
            return false
        }
        return save(data: data, forKey: key, syncable: syncable, accessibility: accessibility)
    }

    /// Saves data to Keychain.
    @discardableResult
    func save(
        data: Data,
        forKey key: String,
        syncable: Bool = true,
        accessibility: Accessibility? = nil
    ) -> Bool {
        let query = baseQuery(forKey: key, service: service, syncable: syncable)
        var attributes: [String: Any] = [kSecValueData as String: data]
        applyAccessibility(accessibility, to: &attributes)
        let updateStatus = store.update(query as CFDictionary, attributes as CFDictionary)

        if updateStatus == errSecSuccess {
            logger.info("Successfully updated keychain item for key: \(key, privacy: .public)")
            cleanupLegacyItems(forKey: key, syncable: syncable)
            return true
        }

        guard updateStatus == errSecItemNotFound else {
            logger.error(
                "Failed to update keychain item for key: \(key, privacy: .public), status: \(updateStatus, privacy: .public)"
            )
            return false
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        applyAccessibility(accessibility, to: &addQuery)
        let addStatus = store.add(addQuery as CFDictionary, nil)

        if addStatus == errSecSuccess {
            logger.info("Successfully saved keychain item for key: \(key, privacy: .public)")
            cleanupLegacyItems(forKey: key, syncable: syncable)
            return true
        }

        if addStatus == errSecDuplicateItem {
            let retryStatus = store.update(query as CFDictionary, attributes as CFDictionary)
            if retryStatus == errSecSuccess {
                logger.info("Successfully updated concurrently created keychain item for key: \(key, privacy: .public)")
                cleanupLegacyItems(forKey: key, syncable: syncable)
                return true
            }

            logger.error(
                "Failed to update concurrently created keychain item for key: \(key, privacy: .public), status: \(retryStatus, privacy: .public)"
            )
            return false
        }

        logger.error(
            "Failed to save keychain item for key: \(key, privacy: .public), status: \(addStatus, privacy: .public)"
        )
        return false
    }

    /// Retrieves a string value from Keychain.
    func getString(forKey key: String, syncable: Bool = true) -> String? {
        guard let data = getData(forKey: key, syncable: syncable) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Retrieves a string while distinguishing missing data from unavailable storage.
    func readString(forKey key: String, syncable: Bool = true) -> ReadResult<String> {
        switch readData(forKey: key, syncable: syncable) {
        case .value(let data):
            guard let value = String(data: data, encoding: .utf8) else {
                logger.error("Failed to decode keychain string for key: \(key, privacy: .public)")
                return .unavailable(errSecDecode)
            }
            return .value(value)
        case .notFound:
            return .notFound
        case .unavailable(let status):
            return .unavailable(status)
        }
    }

    /// Retrieves data from Keychain.
    func getData(forKey key: String, syncable: Bool = true) -> Data? {
        guard case .value(let data) = readData(forKey: key, syncable: syncable) else {
            return nil
        }
        return data
    }

    /// Retrieves data while preserving the Security framework status.
    func readData(forKey key: String, syncable: Bool = true) -> ReadResult<Data> {
        var query = baseQuery(forKey: key, service: service, syncable: syncable)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = store.copyMatching(query as CFDictionary, &result)

        if status == errSecSuccess {
            guard let data = result as? Data else {
                logger.error("Keychain returned invalid data for key: \(key, privacy: .public)")
                return .unavailable(errSecDecode)
            }
            return .value(data)
        }

        if status == errSecItemNotFound {
            if let legacyService {
                var legacyQuery = baseQuery(forKey: key, service: legacyService, syncable: syncable)
                legacyQuery[kSecReturnData as String] = kCFBooleanTrue
                legacyQuery[kSecMatchLimit as String] = kSecMatchLimitOne

                var legacyResult: AnyObject?
                let legacyStatus = store.copyMatching(legacyQuery as CFDictionary, &legacyResult)

                if legacyStatus == errSecSuccess {
                    guard let legacyData = legacyResult as? Data else {
                        logger.error("Legacy keychain returned invalid data for key: \(key, privacy: .public)")
                        return .unavailable(errSecDecode)
                    }
                    migrateLegacyData(legacyData, forKey: key, syncable: syncable)
                    return .value(legacyData)
                }

                if legacyStatus != errSecItemNotFound {
                    logger.error(
                        "Failed to read legacy keychain item for key: \(key, privacy: .public), status: \(legacyStatus, privacy: .public)"
                    )
                    return .unavailable(legacyStatus)
                }
            }

            if !useDataProtectionKeychain, let legacyData = defaults.data(forKey: legacyLocalPrefix + key) {
                _ = save(data: legacyData, forKey: key, syncable: false)
                return .value(legacyData)
            }

            return .notFound
        }

        logger.error(
            "Failed to retrieve keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
        )
        return .unavailable(status)
    }

    /// Deletes an item from Keychain (and any legacy namespace copy so it cannot resurrect).
    @discardableResult
    func delete(forKey key: String, syncable: Bool = true) -> Bool {
        let query = baseQuery(forKey: key, service: service, syncable: syncable)
        let status = store.delete(query as CFDictionary)
        let primaryDeleted = (status == errSecSuccess || status == errSecItemNotFound)

        if !primaryDeleted {
            logger.error(
                "Failed to delete keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
            )
        } else if status == errSecSuccess {
            logger.info("Successfully deleted keychain item for key: \(key, privacy: .public)")
        }

        var legacyDeleted = true
        if let legacyService {
            let legacyQuery = baseQuery(forKey: key, service: legacyService, syncable: syncable)
            let legacyStatus = store.delete(legacyQuery as CFDictionary)
            legacyDeleted = (legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound)
            if !legacyDeleted {
                logger.error(
                    "Failed to delete legacy keychain item for key: \(key, privacy: .public), status: \(legacyStatus, privacy: .public)"
                )
            }
        }

        if primaryDeleted && legacyDeleted {
            removeLegacyLocalFallback(forKey: key)
            return true
        }
        return false
    }

    /// Checks if a key exists in Keychain. Returns nil when the Keychain can't answer
    /// (for example while it's locked), so callers can tell that apart from a missing key.
    func exists(forKey key: String, syncable: Bool = true) -> Bool? {
        var query = baseQuery(forKey: key, service: service, syncable: syncable)
        query[kSecReturnData as String] = kCFBooleanFalse

        let status = store.copyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            if let legacyService {
                var legacyQuery = baseQuery(forKey: key, service: legacyService, syncable: syncable)
                legacyQuery[kSecReturnData as String] = kCFBooleanFalse
                let legacyStatus = store.copyMatching(legacyQuery as CFDictionary, nil)
                switch legacyStatus {
                case errSecSuccess:
                    return true
                case errSecItemNotFound:
                    break
                default:
                    logger.error(
                        "Failed to check legacy keychain item for key: \(key, privacy: .public), status: \(legacyStatus, privacy: .public)"
                    )
                    return nil
                }
            }

            if !useDataProtectionKeychain {
                return defaults.data(forKey: legacyLocalPrefix + key) != nil
            }
            return false
        default:
            logger.error(
                "Failed to check keychain item for key: \(key, privacy: .public), status: \(status, privacy: .public)"
            )
            return nil
        }
    }

    // MARK: - Private Helpers

    /// Copies a legacy Keychain item into the primary namespace without overwriting a newer item.
    /// Only removes the legacy item once the primary write succeeds (or a primary item already exists).
    private func migrateLegacyData(_ data: Data, forKey key: String, syncable: Bool) {
        var addQuery = baseQuery(forKey: key, service: service, syncable: syncable)
        addQuery[kSecValueData as String] = data
        let addStatus = store.add(addQuery as CFDictionary, nil)

        if addStatus == errSecSuccess {
            logger.info("Migrated keychain item to \(self.service, privacy: .public) for key: \(key, privacy: .public)")
            cleanupLegacyItems(forKey: key, syncable: syncable)
        } else if addStatus == errSecDuplicateItem {
            // A newer credential was written concurrently; never overwrite it, just clean up legacy.
            cleanupLegacyItems(forKey: key, syncable: syncable)
        } else {
            logger.error(
                "Failed to migrate keychain item for key: \(key, privacy: .public), status: \(addStatus, privacy: .public)"
            )
        }
    }

    /// Creates a base Keychain query.
    private func baseQuery(forKey key: String, service: String, syncable: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]

        if useDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true

            if syncable {
                query[kSecAttrSynchronizable as String] = kCFBooleanTrue
            }
        }

        return query
    }

    private func applyAccessibility(_ accessibility: Accessibility?, to attributes: inout [String: Any]) {
        if useDataProtectionKeychain, let accessibility {
            attributes[kSecAttrAccessible as String] = accessibility.value
        }
    }

    private func cleanupLegacyItems(forKey key: String, syncable: Bool) {
        if let legacyService {
            let legacyQuery = baseQuery(forKey: key, service: legacyService, syncable: syncable)
            let status = store.delete(legacyQuery as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                logger.error(
                    "Failed to remove legacy keychain item after migration for key: \(key, privacy: .public), status: \(status, privacy: .public)"
                )
            }
        }
        removeLegacyLocalFallback(forKey: key)
    }

    // Removes the old local UserDefaults copy after secure storage succeeds or the credential is deleted.
    private func removeLegacyLocalFallback(forKey key: String) {
        if !useDataProtectionKeychain {
            defaults.removeObject(forKey: legacyLocalPrefix + key)
        }
    }
}
