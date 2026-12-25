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

    fileprivate func writePersistentMetadata(_ data: Data, to url: URL) {
        if isPrivileged {
            ensurePersistentDirectoryPermissionsIfPrivileged()
            try? data.write(to: url, options: .atomic)
            try? cmdChangeOwner(url, owner: 501, groupOwner: 501, recursively: false)
        } else {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                // Self-heal directory ownership if an earlier privileged run created it as root.
                try? cmdChangeOwner(Self.persistentPlugInsRootURL, owner: 501, groupOwner: 501, recursively: false)
                try? cmdChangeOwner(persistentPlugInsDirectoryURL, owner: 501, groupOwner: 501, recursively: false)
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    fileprivate func removePersistentMetadata(at url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            try? cmdRemove(url, recursively: false)
        }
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

    fileprivate static let hostPreferencesFileName = ".inject-hosts.json"
    fileprivate static let lastUsedDatesFileName = ".inject-usage.json"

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
        let url = persistentPlugInsRootURL
            .appendingPathComponent(bid, isDirectory: true)
            .appendingPathComponent(hostPreferencesFileName)
        return decodeHostPreferences(at: url)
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

        var merged = Self.storedHostPreferences(bid: appID)
        for (name, preference) in preferences {
            merged[name] = preference
        }
        writeHostPreferences(merged)
    }

    func removeStoredHostPreferences(forAssetNames names: [String]) {
        guard !names.isEmpty else {
            return
        }

        var merged = Self.storedHostPreferences(bid: appID)
        for name in names {
            merged.removeValue(forKey: name)
        }
        writeHostPreferences(merged)
    }

    fileprivate func writeHostPreferences(_ preferences: [String: HostPreference]) {
        let url = persistentPlugInsDirectoryURL.appendingPathComponent(Self.hostPreferencesFileName)
        if preferences.isEmpty {
            removePersistentMetadata(at: url)
            return
        }

        let payload = Dictionary(uniqueKeysWithValues: preferences.map { ($0.key, $0.value.storageValue) })
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        writePersistentMetadata(data, to: url)
    }

    fileprivate static func decodeHostPreferences(at url: URL) -> [String: HostPreference] {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: payload.map { ($0.key, HostPreference(storageValue: $0.value)) })
    }

    static func lastUsedDates(bid: String) -> [String: Date] {
        let url = persistentPlugInsRootURL
            .appendingPathComponent(bid, isDirectory: true)
            .appendingPathComponent(lastUsedDatesFileName)
        return decodeLastUsedDates(at: url)
    }

    func recordLastUsedDates(for assetURLs: [URL], at date: Date = Date()) {
        let names = filteredURLs(assetURLs).map(\.lastPathComponent)
        guard !names.isEmpty else {
            return
        }

        var merged = Self.lastUsedDates(bid: appID)
        for name in names {
            merged[name] = date
        }
        writeLastUsedDates(merged)
    }

    func removeLastUsedDates(forAssetNames names: [String]) {
        guard !names.isEmpty else {
            return
        }

        var merged = Self.lastUsedDates(bid: appID)
        for name in names {
            merged.removeValue(forKey: name)
        }
        writeLastUsedDates(merged)
    }

    fileprivate func writeLastUsedDates(_ dates: [String: Date]) {
        let url = persistentPlugInsDirectoryURL.appendingPathComponent(Self.lastUsedDatesFileName)
        if dates.isEmpty {
            removePersistentMetadata(at: url)
            return
        }

        let payload = Dictionary(uniqueKeysWithValues: dates.map { ($0.key, $0.value.timeIntervalSince1970) })
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        writePersistentMetadata(data, to: url)
    }

    fileprivate static func decodeLastUsedDates(at url: URL) -> [String: Date] {
        guard let data = try? Data(contentsOf: url),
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
