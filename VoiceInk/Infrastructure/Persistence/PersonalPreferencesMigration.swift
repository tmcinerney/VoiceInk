import Foundation
import os

/// Migrates UserDefaults persisted under the previous personal bundle identifier
/// (`com.tmcinerney.voiceink`) into the current app domain before consumers read them.
enum PersonalPreferencesMigration {
    static let legacyDomainName = "com.tmcinerney.voiceink"
    static let migrationMarkerKey = "personalPreferencesMigratedFromComTmcinerneyVoiceInkV1"

    private static let logger = Logger(subsystem: "sh.trav.voiceink", category: "PersonalPreferencesMigration")
    private static let lock = NSLock()
    private static var hasRunForStandardDefaults = false

    @discardableResult
    static func migrateIfNeeded(
        targetDefaults: UserDefaults = .standard,
        legacyDomainName: String = legacyDomainName,
        targetDomainName: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        let isStandard = targetDefaults === UserDefaults.standard
        if isStandard {
            lock.lock()
            if hasRunForStandardDefaults {
                lock.unlock()
                return false
            }
            hasRunForStandardDefaults = true
            lock.unlock()
        }

        if targetDomainName == legacyDomainName {
            return false
        }

        if targetDefaults.bool(forKey: migrationMarkerKey) {
            return false
        }

        guard let legacyValues = targetDefaults.persistentDomain(forName: legacyDomainName),
              !legacyValues.isEmpty
        else {
            targetDefaults.set(true, forKey: migrationMarkerKey)
            return false
        }

        let existingKeys: Set<String>
        if let targetDomainName,
           let existingDomain = targetDefaults.persistentDomain(forName: targetDomainName)
        {
            existingKeys = Set(existingDomain.keys)
        } else {
            existingKeys = []
        }

        var migratedCount = 0
        for (key, value) in legacyValues {
            guard key != migrationMarkerKey else { continue }
            guard !existingKeys.contains(key) else { continue }
            // Also guard against keys already set on targetDefaults when targetDomainName is nil
            if targetDomainName == nil && targetDefaults.object(forKey: key) != nil {
                continue
            }
            targetDefaults.set(value, forKey: key)
            migratedCount += 1
        }

        targetDefaults.set(true, forKey: migrationMarkerKey)
        if migratedCount > 0 {
            logger.info("Migrated \(migratedCount, privacy: .public) preferences from \(legacyDomainName, privacy: .public)")
        }
        return migratedCount > 0
    }
}
