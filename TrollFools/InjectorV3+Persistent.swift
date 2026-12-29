//
//  InjectorV3+Persistent.swift
//  TrollFools
//
//  Created by Rachel on 10/9/2025.
//

import Foundation

extension InjectorV3 {
    func persist(_ assetURLs: [URL]) throws {
        let urls = filteredURLs(assetURLs)
        guard !urls.isEmpty else {
            return
        }
        ensurePersistentDirectoryPermissionsIfPrivileged()
        for filteredURL in urls {
            let destURL = persistentPlugInsDirectoryURL.appendingPathComponent(filteredURL.lastPathComponent)
            try cmdCopy(from: filteredURL, to: destURL, overwrite: true)
            try cmdChangeOwner(destURL, owner: 501, groupOwner: 501, recursively: checkIsDirectory(destURL))
        }
    }

    func persistIfNecessaryOrThrow(_ assetURLs: [URL]) throws {
        var urlsToPersist = [URL]()
        let fileManager = FileManager.default
        for filteredURL in filteredURLs(assetURLs) {
            let destURL = persistentPlugInsDirectoryURL.appendingPathComponent(filteredURL.lastPathComponent)
            if !fileManager.fileExists(atPath: destURL.path) {
                urlsToPersist.append(filteredURL)
            }
        }
        try persist(urlsToPersist)
    }

    func persistIfNecessary(_ assetURLs: [URL]) {
        try? persistIfNecessaryOrThrow(assetURLs)
    }

    fileprivate func ensurePersistentDirectoryPermissionsIfPrivileged() {
        guard isPrivileged else {
            return
        }
        let rootURL = Self.persistentPlugInsRootURL
        let parentURL = rootURL.deletingLastPathComponent()
        let appDirURL = persistentPlugInsDirectoryURL
        try? cmdChangeOwner(parentURL, owner: 501, groupOwner: 501, recursively: false)
        try? cmdChangeOwner(rootURL, owner: 501, groupOwner: 501, recursively: false)
        try? cmdChangeOwner(appDirURL, owner: 501, groupOwner: 501, recursively: false)
    }

    fileprivate static let persistentMetadataLock = NSRecursiveLock()

    fileprivate static func withMetadataLock<T>(_ body: () throws -> T) rethrows -> T {
        persistentMetadataLock.lock()
        defer { persistentMetadataLock.unlock() }
        return try body()
    }

    fileprivate static func ensureMetadataDirectoryPermissionsIfPrivileged(for bid: String) {
        guard geteuid() == 0 else {
            return
        }
        let rootURL = persistentMetadataRootURL
        let parentURL = rootURL.deletingLastPathComponent()
        let appDirURL = persistentMetadataDirectoryURL(for: bid)
        try? FileManager.default.createDirectory(at: appDirURL, withIntermediateDirectories: true)
        for dirURL in [parentURL, rootURL, appDirURL] {
            dirURL.withUnsafeFileSystemRepresentation { path in
                if let path { _ = lchown(path, 501, 501) }
            }
        }
    }

    fileprivate static func readMetadataData(at url: URL) -> Data? {
        if let data = try? Data(contentsOf: url) {
            return data
        }
        if geteuid() != 0 && FileManager.default.fileExists(atPath: url.path) {
            try? privilegedChangeOwner(url, owner: 501, groupOwner: 501, recursively: false)
            return try? Data(contentsOf: url)
        }
        return nil
    }

    @discardableResult
    fileprivate static func writePersistentMetadata(_ data: Data, to url: URL, bid: String) -> Bool {
        let rootURL = persistentMetadataRootURL
        let parentURL = rootURL.deletingLastPathComponent()
        let appDirURL = persistentMetadataDirectoryURL(for: bid)
        if geteuid() == 0 {
            ensureMetadataDirectoryPermissionsIfPrivileged(for: bid)
            do {
                try data.write(to: url, options: .atomic)
                url.withUnsafeFileSystemRepresentation { path in
                    if let path { _ = lchown(path, 501, 501) }
                }
                return true
            } catch {
                return false
            }
        } else {
            do {
                try FileManager.default.createDirectory(at: appDirURL, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                return true
            } catch {
                // Self-heal directory and file ownership if an earlier privileged run created them as root.
                try? privilegedMakeDirectory(at: appDirURL, withIntermediateDirectories: true)
                try? privilegedChangeOwner(parentURL, owner: 501, groupOwner: 501, recursively: false)
                try? privilegedChangeOwner(rootURL, owner: 501, groupOwner: 501, recursively: false)
                try? privilegedChangeOwner(appDirURL, owner: 501, groupOwner: 501, recursively: true)
                do {
                    try FileManager.default.createDirectory(at: appDirURL, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }
        }
    }

    fileprivate static func removeDirectoryIfEmpty(at dirURL: URL) {
        dirURL.withUnsafeFileSystemRepresentation { path in
            if let path { _ = rmdir(path) }
        }
    }

    fileprivate static func removePersistentMetadata(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            try? privilegedRemove(url, recursively: false)
        }
        removeDirectoryIfEmpty(at: url.deletingLastPathComponent())
    }

    func desist(_ assetURLs: [URL]) {
        let filtered = filteredURLs(assetURLs)
        for filteredURL in filtered {
            let destURL = persistentPlugInsDirectoryURL.appendingPathComponent(filteredURL.lastPathComponent)
            try? cmdRemove(destURL, recursively: checkIsDirectory(destURL))
        }
        let assetNames = filtered.map(\.lastPathComponent)
        removeStoredHostPreferences(forAssetNames: assetNames)
        removeLastUsedDates(forAssetNames: assetNames)
        Self.removeLastEnabledPlugInNames(assetNames, bid: appID)
    }

    fileprivate static let hostPreferencesFileName = "inject-hosts.json"
    fileprivate static let lastUsedDatesFileName = "inject-usage.json"
    fileprivate static let legacyHostPreferencesFileName = ".inject-hosts.json"
    fileprivate static let legacyLastUsedDatesFileName = ".inject-usage.json"

    fileprivate static func metadataFileURL(bid: String, fileName: String) -> URL {
        persistentMetadataDirectoryURL(for: bid).appendingPathComponent(fileName)
    }

    fileprivate static func legacyMetadataFileURL(bid: String, fileName: String) -> URL {
        persistentPlugInsRootURL
            .appendingPathComponent(bid, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// Migrates legacy `.inject-hosts.json` and `.inject-usage.json` out of
    /// `PersistentPlugins/<bid>/` into `PluginMetadata/<bid>/` and removes the legacy files.
    static func migrateLegacyPersistentMetadataIfNeeded() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: persistentPlugInsRootURL.path) else {
            return
        }
        for bid in entries where !bid.hasPrefix(".") {
            var isDirectory: ObjCBool = false
            let dirURL = persistentPlugInsRootURL.appendingPathComponent(bid, isDirectory: true)
            guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            let legacyHostsURL = legacyMetadataFileURL(bid: bid, fileName: legacyHostPreferencesFileName)
            if fm.fileExists(atPath: legacyHostsURL.path) {
                _ = storedHostPreferences(bid: bid)
            }
            let legacyUsageURL = legacyMetadataFileURL(bid: bid, fileName: legacyLastUsedDatesFileName)
            if fm.fileExists(atPath: legacyUsageURL.path) {
                _ = lastUsedDates(bid: bid)
            }
        }
    }

    private static func lastEnabledStorageKey(bid: String) -> String {
        "LastEnabledPlugIns-\(bid)"
    }

    static func lastEnabledPlugInNames(bid: String) -> [String] {
        UserDefaults.standard.stringArray(forKey: lastEnabledStorageKey(bid: bid)) ?? []
    }

    static func replaceLastEnabledPlugInNames(_ names: [String], bid: String) {
        var unique = [String]()
        for name in names where !unique.contains(name) {
            unique.append(name)
        }
        guard !unique.isEmpty else {
            return
        }
        UserDefaults.standard.set(unique, forKey: lastEnabledStorageKey(bid: bid))
    }

    static func unionLastEnabledPlugInNames(_ names: [String], bid: String) {
        var merged = lastEnabledPlugInNames(bid: bid)
        for name in names where !merged.contains(name) {
            merged.append(name)
        }
        replaceLastEnabledPlugInNames(merged, bid: bid)
    }

    static func removeLastEnabledPlugInNames(_ names: [String], bid: String) {
        let dropping = Set(names)
        let merged = lastEnabledPlugInNames(bid: bid).filter { !dropping.contains($0) }
        let key = lastEnabledStorageKey(bid: bid)
        if merged.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(merged, forKey: key)
        }
    }

    static func storedHostPreferences(bid: String) -> [String: HostPreference] {
        withMetadataLock {
            let currentURL = metadataFileURL(bid: bid, fileName: hostPreferencesFileName)
            let legacyURL = legacyMetadataFileURL(bid: bid, fileName: legacyHostPreferencesFileName)
            var current = decodeHostPreferences(at: currentURL)

            if FileManager.default.fileExists(atPath: legacyURL.path) {
                let legacy = decodeHostPreferences(at: legacyURL)
                if legacy.isEmpty {
                    removePersistentMetadata(at: legacyURL)
                } else {
                    for (name, preference) in legacy where current[name] == nil {
                        current[name] = preference
                    }
                    if writeHostPreferences(current, bid: bid, removeLegacy: false) {
                        removePersistentMetadata(at: legacyURL)
                    }
                }
            }

            return current
        }
    }

    func storedHostPreferences(forAssetNames names: [String]) -> [String: HostPreference] {
        let stored = Self.storedHostPreferences(bid: appID)
        var result = [String: HostPreference]()
        for name in names {
            if let preference = stored[name] {
                result[name] = preference
            }
        }
        return result
    }

    func persistHostPreferences(_ preferences: [String: HostPreference]) {
        guard !preferences.isEmpty else {
            return
        }

        Self.withMetadataLock {
            var merged = Self.storedHostPreferences(bid: appID)
            for (name, preference) in preferences {
                merged[name] = preference
            }
            Self.writeHostPreferences(merged, bid: appID)
        }
    }

    func removeStoredHostPreferences(forAssetNames names: [String]) {
        guard !names.isEmpty else {
            return
        }

        Self.withMetadataLock {
            var merged = Self.storedHostPreferences(bid: appID)
            for name in names {
                merged.removeValue(forKey: name)
            }
            Self.writeHostPreferences(merged, bid: appID)
        }
    }

    @discardableResult
    fileprivate static func writeHostPreferences(
        _ preferences: [String: HostPreference],
        bid: String,
        removeLegacy: Bool = true
    ) -> Bool {
        let url = metadataFileURL(bid: bid, fileName: hostPreferencesFileName)
        let legacyURL = legacyMetadataFileURL(bid: bid, fileName: legacyHostPreferencesFileName)
        if preferences.isEmpty {
            removePersistentMetadata(at: url)
            if removeLegacy {
                removePersistentMetadata(at: legacyURL)
            }
            return true
        }

        let payload = Dictionary(uniqueKeysWithValues: preferences.map { ($0.key, $0.value.storageValue) })
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        let wrote = writePersistentMetadata(data, to: url, bid: bid)
        if wrote && removeLegacy {
            removePersistentMetadata(at: legacyURL)
        }
        return wrote
    }

    fileprivate static func decodeHostPreferences(at url: URL) -> [String: HostPreference] {
        guard let data = readMetadataData(at: url),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: payload.map { ($0.key, HostPreference(storageValue: $0.value)) })
    }

    static func lastUsedDates(bid: String) -> [String: Date] {
        withMetadataLock {
            let currentURL = metadataFileURL(bid: bid, fileName: lastUsedDatesFileName)
            let legacyURL = legacyMetadataFileURL(bid: bid, fileName: legacyLastUsedDatesFileName)
            var current = decodeLastUsedDates(at: currentURL)

            if FileManager.default.fileExists(atPath: legacyURL.path) {
                let legacy = decodeLastUsedDates(at: legacyURL)
                if legacy.isEmpty {
                    removePersistentMetadata(at: legacyURL)
                } else {
                    for (name, date) in legacy {
                        if let existing = current[name] {
                            if date > existing {
                                current[name] = date
                            }
                        } else {
                            current[name] = date
                        }
                    }
                    if writeLastUsedDates(current, bid: bid, removeLegacy: false) {
                        removePersistentMetadata(at: legacyURL)
                    }
                }
            }

            return current
        }
    }

    func recordLastUsedDates(for assetURLs: [URL], at date: Date = Date()) {
        let names = filteredURLs(assetURLs).map(\.lastPathComponent)
        guard !names.isEmpty else {
            return
        }

        Self.withMetadataLock {
            var merged = Self.lastUsedDates(bid: appID)
            for name in names {
                merged[name] = date
            }
            Self.writeLastUsedDates(merged, bid: appID)
        }
    }

    func removeLastUsedDates(forAssetNames names: [String]) {
        guard !names.isEmpty else {
            return
        }

        Self.withMetadataLock {
            var merged = Self.lastUsedDates(bid: appID)
            for name in names {
                merged.removeValue(forKey: name)
            }
            Self.writeLastUsedDates(merged, bid: appID)
        }
    }

    @discardableResult
    fileprivate static func writeLastUsedDates(
        _ dates: [String: Date],
        bid: String,
        removeLegacy: Bool = true
    ) -> Bool {
        let url = metadataFileURL(bid: bid, fileName: lastUsedDatesFileName)
        let legacyURL = legacyMetadataFileURL(bid: bid, fileName: legacyLastUsedDatesFileName)
        if dates.isEmpty {
            removePersistentMetadata(at: url)
            if removeLegacy {
                removePersistentMetadata(at: legacyURL)
            }
            return true
        }

        let payload = Dictionary(uniqueKeysWithValues: dates.map { ($0.key, $0.value.timeIntervalSince1970) })
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        let wrote = writePersistentMetadata(data, to: url, bid: bid)
        if wrote && removeLegacy {
            removePersistentMetadata(at: legacyURL)
        }
        return wrote
    }

    fileprivate static func decodeLastUsedDates(at url: URL) -> [String: Date] {
        guard let data = readMetadataData(at: url),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return [:]
        }

        var result = [String: Date]()
        for (name, value) in payload {
            if let interval = value as? NSNumber {
                result[name] = Date(timeIntervalSince1970: interval.doubleValue)
            } else if let interval = value as? Double {
                result[name] = Date(timeIntervalSince1970: interval)
            }
        }
        return result
    }

    func persistedAssetURLs(bid: String) -> [URL] {
        let base = Self.persistentPlugInsRootURL.appendingPathComponent(bid, isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: base.path) else {
            return []
        }
        return filteredURLs(contents
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { base.appendingPathComponent($0) })
    }

    func hasPersistedAssets(bid: String) -> Bool {
        let base = Self.persistentPlugInsRootURL.appendingPathComponent(bid, isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: base.path) else {
            return false
        }
        return !filteredURLs(contents.map { base.appendingPathComponent($0) }).isEmpty
    }

    fileprivate func filteredURLs(_ assetURLs: [URL]) -> [URL] {
        assetURLs.filter {
            $0.pathExtension.lowercased() == "bundle" ||
                $0.pathExtension.lowercased() == "dylib" ||
                $0.pathExtension.lowercased() == "framework"
        }
    }
}
