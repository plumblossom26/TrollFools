//
//  AppUpdateRestoreManager.swift
//  TrollFools
//
//  App Store update detection, automatic last-enabled plug-in restoration,
//  and ultra-low-power pure-TrollStore Darwin-event background daemon.
//

import CocoaLumberjackSwift
import Darwin
import Foundation
import UserNotifications
import notify

// MARK: - Shared Engine (Safe for Both UI App & Detached Daemon)

enum AppUpdateRestoreEngine {
    static let daemonArgument = "--restore-daemon"
    static let maxHistoryCount = 60

    static let storageDirectoryURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/TrollFools/AutoInject", isDirectory: true)
        if ensureWritableDirectory(preferred) {
            return preferred
        }
        let fallback = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AutoInject", isDirectory: true)
        _ = ensureWritableDirectory(fallback)
        return fallback
    }()

    static var restoreStateFileURL: URL { storageDirectoryURL.appendingPathComponent("app-restore-state.json") }
    static var restoreLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".restore.lock") }
    static var restoreExecutionLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".restore-exec.lock") }
    static var historyFileURL: URL { storageDirectoryURL.appendingPathComponent("history.json") }
    static var historyLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".history.lock") }
    static var logsDirectoryURL: URL { storageDirectoryURL.appendingPathComponent("Logs", isDirectory: true) }
    static var settingsFileURL: URL { storageDirectoryURL.appendingPathComponent("settings.json") }
    static var daemonLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".daemon.lock") }
    static var daemonMetaFileURL: URL { storageDirectoryURL.appendingPathComponent("daemon.json") }
    static var daemonLogFileURL: URL { storageDirectoryURL.appendingPathComponent("daemon.log") }

    private static let daemonLogLock = NSLock()
    private static let sharedISO8601Formatter = ISO8601DateFormatter()

    private static func ensureWritableDirectory(_ url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return FileManager.default.isWritableFile(atPath: url.path)
        } catch {
            return false
        }
    }

    // MARK: - Cross-Process File Locking

    @discardableResult
    static func withFileLock<T>(at lockURL: URL, nonBlocking: Bool = false, _ body: () throws -> T) rethrows -> T? {
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            return nonBlocking ? nil : try body()
        }
        defer { close(fd) }

        let operation = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
        while flock(fd, operation) != 0 {
            if errno == EINTR {
                continue
            }
            if nonBlocking {
                return nil
            }
            return try body()
        }
        defer { _ = flock(fd, LOCK_UN) }

        return try body()
    }

    // MARK: - Persistent Injector Logs

    static func persistInjectorLog(from injector: InjectorV3, recordID: UUID) -> String? {
        injector.logger.flushLog()
        guard let srcURL = injector.latestLogFileURL else {
            return nil
        }
        let dir = logsDirectoryURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let destURL = dir.appendingPathComponent("\(recordID.uuidString).log")
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: srcURL, to: destURL)
            return destURL.path
        } catch {
            return nil
        }
    }

    static func prunePersistentLogs(keeping recordIDs: Set<UUID>) {
        let dir = logsDirectoryURL
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let keepNames = Set(recordIDs.map { "\($0.uuidString).log" })
        for fileURL in contents where fileURL.pathExtension.lowercased() == "log" {
            if !keepNames.contains(fileURL.lastPathComponent) {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    static func clearPersistentLogs() {
        let dir = logsDirectoryURL
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for fileURL in contents {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    // MARK: - Persistence Helpers

    static func loadSettingsFromDisk() -> AutoInjectSettings {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: settingsFileURL),
              let decoded = try? decoder.decode(AutoInjectSettings.self, from: data)
        else {
            return AutoInjectSettings()
        }
        return decoded
    }

    static func loadSnapshotsUnlocked() -> [String: AppUpdateRestoreSnapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: restoreStateFileURL) else {
            return [:]
        }
        if let decoded = try? decoder.decode([String: AppUpdateRestoreSnapshot].self, from: data) {
            return decoded
        }
        if let list = try? decoder.decode([AppUpdateRestoreSnapshot].self, from: data) {
            return Dictionary(uniqueKeysWithValues: list.map { ($0.bid, $0) })
        }
        return [:]
    }

    static func saveSnapshotsUnlocked(_ snapshots: [String: AppUpdateRestoreSnapshot]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshots) else { return }
        try? data.write(to: restoreStateFileURL, options: .atomic)
    }

    static func loadSnapshots() -> [AppUpdateRestoreSnapshot] {
        let dict = withFileLock(at: restoreLockFileURL) {
            loadSnapshotsUnlocked()
        } ?? [:]
        return dict.values.sorted { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.appName.localizedCaseInsensitiveCompare(rhs.appName) == .orderedAscending
        }
    }

    @discardableResult
    static func appendHistoryRecordsCrossProcess(_ newRecords: [AutoInjectRecord]) -> [AutoInjectRecord] {
        guard !newRecords.isEmpty else { return [] }
        return withFileLock(at: historyLockFileURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var existing = [AutoInjectRecord]()
            if let data = try? Data(contentsOf: historyFileURL),
               let decoded = try? decoder.decode([AutoInjectRecord].self, from: data)
            {
                existing = decoded
            }
            for record in newRecords.reversed() {
                existing.insert(record, at: 0)
            }
            if existing.count > maxHistoryCount {
                existing = Array(existing.prefix(maxHistoryCount))
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(existing) {
                try? data.write(to: historyFileURL, options: .atomic)
            }
            prunePersistentLogs(keeping: Set(existing.map(\.id)))
            return existing
        } ?? []
    }

    // MARK: - Bundle Fingerprinting

    struct InstalledAppInfo {
        let bid: String
        let appName: String
        let teamID: String
        let bundleURL: URL
        let canonicalBundlePath: String
        let shortVersion: String?
        let bundleVersion: String?
        let executableMtime: TimeInterval?

        var versionDisplay: String? {
            if let shortVersion, !shortVersion.isEmpty {
                return shortVersion
            }
            return bundleVersion
        }

        var fingerprint: String {
            "\(canonicalBundlePath)|\(shortVersion ?? "")|\(bundleVersion ?? "")"
        }
    }

    static func canonicalPath(for url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved.hasPrefix("/private/var/") {
            return String(resolved.dropFirst("/private".count))
        }
        return resolved
    }

    static func inspectInstalledApp(bid: String) -> InstalledAppInfo? {
        guard let proxy = LSApplicationProxy(forIdentifier: bid) else {
            return nil
        }
        if proxy.responds(to: #selector(LSApplicationProxy.isInstalled)), !proxy.isInstalled() {
            return nil
        }
        guard let bundleURL = proxy.bundleURL() else {
            return nil
        }

        let canonical = canonicalPath(for: bundleURL)
        guard bundleURL.pathExtension.lowercased() == "app",
              !canonical.lowercased().contains("placeholder"),
              canonical.contains("/var/containers/Bundle/Application/")
        else {
            return nil
        }

        let infoPlistURL = bundleURL.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: infoPlistURL.path),
              let infoDict = NSDictionary(contentsOf: infoPlistURL) as? [String: Any]
        else {
            return nil
        }

        guard let execName = infoDict["CFBundleExecutable"] as? String, !execName.isEmpty else {
            return nil
        }
        let execURL = bundleURL.appendingPathComponent(execName)
        guard let execAttrs = try? FileManager.default.attributesOfItem(atPath: execURL.path),
              let execSize = (execAttrs[.size] as? NSNumber)?.int64Value,
              execSize > 0
        else {
            return nil
        }

        let appType = proxy.applicationType() ?? "User"
        if appType == "User" && !InjectorV3.main.checkIsEligibleAppBundle(bundleURL) {
            return nil
        }

        let shortVersion = (infoDict["CFBundleShortVersionString"] as? String) ?? proxy.shortVersionString()
        let bundleVersion = infoDict["CFBundleVersion"] as? String
        let execMtime = (execAttrs[.modificationDate] as? Date)?.timeIntervalSince1970
        let appName = proxy.localizedName() ?? (infoDict["CFBundleDisplayName"] as? String) ?? (infoDict["CFBundleName"] as? String) ?? bid
        let teamID = proxy.teamID() ?? "0000000000"

        return InstalledAppInfo(
            bid: bid,
            appName: appName,
            teamID: teamID,
            bundleURL: bundleURL,
            canonicalBundlePath: canonical,
            shortVersion: shortVersion,
            bundleVersion: bundleVersion,
            executableMtime: execMtime
        )
    }

    private static func perAppInjectorOptions(bid: String) -> (weak: Bool, preferMain: Bool, fallback: Bool, strategyRaw: String) {
        let defaults = UserDefaults.standard
        let useWeak = defaults.object(forKey: "UseWeakReference-\(bid)") as? Bool ?? true
        let preferMain = defaults.object(forKey: "PreferMainExecutable-\(bid)") as? Bool ?? false
        let fallback = defaults.object(forKey: "UseFrameworkEnumerationFallback-\(bid)") as? Bool ?? true
        let strategyRaw = defaults.string(forKey: "InjectStrategy-\(bid)") ?? InjectorV3.Strategy.lexicographic.rawValue
        return (useWeak, preferMain, fallback, strategyRaw)
    }

    // MARK: - Snapshot Mutation Hooks

    /// Call whenever plug-ins are injected, enabled, or restored for an app.
    static func recordActiveSnapshot(
        bid: String,
        bundleURL: URL? = nil,
        appName: String? = nil,
        enabledPlugInNames: [String]? = nil
    ) {
        let info = inspectInstalledApp(bid: bid)
        let resolvedURL = info?.bundleURL ?? bundleURL
        guard let resolvedURL else { return }

        let liveNames: [String]
        if let enabledPlugInNames, !enabledPlugInNames.isEmpty {
            liveNames = uniqueOrdered(enabledPlugInNames)
        } else {
            let liveFromBundle = InjectorV3.main.injectedAssetURLsInBundle(resolvedURL).map(\.lastPathComponent)
            if !liveFromBundle.isEmpty {
                liveNames = uniqueOrdered(liveFromBundle)
            } else {
                liveNames = uniqueOrdered(InjectorV3.lastEnabledPlugInNames(bid: bid))
            }
        }

        guard !liveNames.isEmpty else { return }

        let opts = perAppInjectorOptions(bid: bid)
        let now = Date()

        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            let existing = all[bid]
            let snapshot = AppUpdateRestoreSnapshot(
                bid: bid,
                appName: info?.appName ?? appName ?? existing?.appName ?? bid,
                lastBundlePath: info?.canonicalBundlePath ?? canonicalPath(for: resolvedURL),
                lastShortVersion: info?.shortVersion ?? existing?.lastShortVersion,
                lastBundleVersion: info?.bundleVersion ?? existing?.lastBundleVersion,
                lastExecutableMtime: info?.executableMtime ?? existing?.lastExecutableMtime,
                lastEnabledPlugIns: liveNames,
                useWeakReference: opts.weak,
                preferMainExecutable: opts.preferMain,
                useFrameworkEnumerationFallback: opts.fallback,
                injectStrategyRaw: opts.strategyRaw,
                explicitlyDisabledAll: false,
                lastFailedFingerprint: nil,
                lastFailedMessage: nil,
                lastRestoredDate: existing?.lastRestoredDate,
                updatedAt: now
            )
            all[bid] = snapshot
            saveSnapshotsUnlocked(all)
        }
    }

    /// Call when a user manually toggles off specific plug-in(s) without disabling all.
    static func recordPlugInsDisabled(bid: String, removedNames: [String], bundleURL: URL? = nil, appName: String? = nil) {
        let dropping = Set(removedNames)
        let info = inspectInstalledApp(bid: bid)
        let resolvedURL = info?.bundleURL ?? bundleURL

        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            guard var snapshot = all[bid] else { return }

            let liveNames: [String]
            if let resolvedURL {
                liveNames = uniqueOrdered(InjectorV3.main.injectedAssetURLsInBundle(resolvedURL).map(\.lastPathComponent))
            } else {
                liveNames = snapshot.lastEnabledPlugIns.filter { !dropping.contains($0) }
            }

            snapshot.lastEnabledPlugIns = liveNames
            if let info {
                snapshot.appName = info.appName
                snapshot.lastBundlePath = info.canonicalBundlePath
                snapshot.lastShortVersion = info.shortVersion
                snapshot.lastBundleVersion = info.bundleVersion
                snapshot.lastExecutableMtime = info.executableMtime
            } else if let appName {
                snapshot.appName = appName
            }
            snapshot.explicitlyDisabledAll = liveNames.isEmpty
            snapshot.updatedAt = Date()
            all[bid] = snapshot
            saveSnapshotsUnlocked(all)
        }
    }

    /// Call when a user explicitly taps "Disable All" so auto-restore never re-enables them.
    static func recordExplicitDisableAll(bid: String, bundleURL: URL? = nil, appName: String? = nil) {
        let info = inspectInstalledApp(bid: bid)
        let now = Date()

        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            var snapshot = all[bid] ?? AppUpdateRestoreSnapshot(
                bid: bid,
                appName: info?.appName ?? appName ?? bid,
                lastBundlePath: info?.canonicalBundlePath ?? (bundleURL.map { canonicalPath(for: $0) } ?? "")
            )
            if let info {
                snapshot.appName = info.appName
                snapshot.lastBundlePath = info.canonicalBundlePath
                snapshot.lastShortVersion = info.shortVersion
                snapshot.lastBundleVersion = info.bundleVersion
                snapshot.lastExecutableMtime = info.executableMtime
            }
            snapshot.explicitlyDisabledAll = true
            snapshot.updatedAt = now
            all[bid] = snapshot
            saveSnapshotsUnlocked(all)
        }
    }

    /// Call when plug-ins are permanently ejected/desisted from an app.
    static func recordDesisted(bid: String, removedNames: [String]? = nil) {
        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            guard var snapshot = all[bid] else { return }

            if let removedNames {
                let dropping = Set(removedNames)
                snapshot.lastEnabledPlugIns.removeAll { dropping.contains($0) }
                if snapshot.lastEnabledPlugIns.isEmpty && !InjectorV3.main.hasPersistedAssets(bid: bid) {
                    all.removeValue(forKey: bid)
                } else {
                    if snapshot.lastEnabledPlugIns.isEmpty {
                        snapshot.explicitlyDisabledAll = true
                    }
                    snapshot.updatedAt = Date()
                    all[bid] = snapshot
                }
            } else {
                all.removeValue(forKey: bid)
            }
            saveSnapshotsUnlocked(all)
        }
    }

    /// Bootstraps snapshots for apps that were already injected before installing this update.
    /// Ensures every currently-injected app has persisted copies and an active bundle fingerprint.
    static func syncExistingInjectedAppSnapshots() {
        let proxies: [LSApplicationProxy] = LSApplicationWorkspace.default().allApplications() ?? []
        var discovered = [(info: InstalledAppInfo, liveURLs: [URL])]()

        for proxy in proxies {
            guard let bid = proxy.applicationIdentifier(),
                  !bid.hasPrefix("wiki.qaq."),
                  !bid.hasPrefix("com.82flex."),
                  !bid.hasPrefix("ch.xxtou."),
                  let info = inspectInstalledApp(bid: bid)
            else {
                continue
            }

            let liveURLs = InjectorV3.main.injectedAssetURLsInBundle(info.bundleURL)
            guard !liveURLs.isEmpty else { continue }
            discovered.append((info, liveURLs))
        }

        guard !discovered.isEmpty else { return }

        // Ensure persisted copies exist on disk for any already-injected app (only opens InjectorV3 if missing)
        for item in discovered {
            let persistDir = InjectorV3.persistentPlugInsRootURL.appendingPathComponent(item.info.bid, isDirectory: true)
            let missingPersist = item.liveURLs.contains {
                !FileManager.default.fileExists(atPath: persistDir.appendingPathComponent($0.lastPathComponent).path)
            }
            if missingPersist, let injector = try? InjectorV3(item.info.bundleURL, loggerType: .os) {
                if injector.appID.isEmpty { injector.appID = item.info.bid }
                injector.persistIfNecessary(item.liveURLs)
            }
            InjectorV3.unionLastEnabledPlugInNames(item.liveURLs.map(\.lastPathComponent), bid: item.info.bid)
        }

        let now = Date()
        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            var changed = false

            for item in discovered {
                let bid = item.info.bid
                let liveNames = uniqueOrdered(item.liveURLs.map(\.lastPathComponent))
                let opts = perAppInjectorOptions(bid: bid)

                if var existing = all[bid] {
                    // Refresh live active snapshot if bundle path or live plug-in list changed while already injected
                    if existing.lastBundlePath != item.info.canonicalBundlePath ||
                        existing.lastShortVersion != item.info.shortVersion ||
                        existing.lastBundleVersion != item.info.bundleVersion ||
                        existing.lastEnabledPlugIns != liveNames ||
                        existing.explicitlyDisabledAll
                    {
                        existing.appName = item.info.appName
                        existing.lastBundlePath = item.info.canonicalBundlePath
                        existing.lastShortVersion = item.info.shortVersion
                        existing.lastBundleVersion = item.info.bundleVersion
                        existing.lastExecutableMtime = item.info.executableMtime
                        existing.lastEnabledPlugIns = liveNames
                        existing.useWeakReference = opts.weak
                        existing.preferMainExecutable = opts.preferMain
                        existing.useFrameworkEnumerationFallback = opts.fallback
                        existing.injectStrategyRaw = opts.strategyRaw
                        existing.explicitlyDisabledAll = false
                        existing.lastFailedFingerprint = nil
                        existing.lastFailedMessage = nil
                        existing.updatedAt = now
                        all[bid] = existing
                        changed = true
                    }
                } else {
                    all[bid] = AppUpdateRestoreSnapshot(
                        bid: bid,
                        appName: item.info.appName,
                        lastBundlePath: item.info.canonicalBundlePath,
                        lastShortVersion: item.info.shortVersion,
                        lastBundleVersion: item.info.bundleVersion,
                        lastExecutableMtime: item.info.executableMtime,
                        lastEnabledPlugIns: liveNames,
                        useWeakReference: opts.weak,
                        preferMainExecutable: opts.preferMain,
                        useFrameworkEnumerationFallback: opts.fallback,
                        injectStrategyRaw: opts.strategyRaw,
                        explicitlyDisabledAll: false,
                        updatedAt: now
                    )
                    changed = true
                }
            }

            if changed {
                saveSnapshotsUnlocked(all)
            }
        }
    }

    // MARK: - Core App Update Detection & Auto-Restore

    /// Scans all tracked apps under a dedicated cross-process execution lock (keeping `restoreLockFileURL`
    /// free for fast UI state reads/writes), detects App Store updates, and restores previously enabled plug-ins.
    static func checkAndRestoreUpdatedApps(
        triggerSource: AutoInjectTriggerSource,
        forceRetryFailed: Bool,
        postNotifications: Bool,
        shouldStop: (() -> Bool)? = nil
    ) -> [AppUpdateRestoreOutcome] {
        var outcomes = [AppUpdateRestoreOutcome]()
        var newRecords = [AutoInjectRecord]()

        _ = withFileLock(at: restoreExecutionLockFileURL) {
            let initialSnapshots = withFileLock(at: restoreLockFileURL) {
                loadSnapshotsUnlocked()
            } ?? [:]
            guard !initialSnapshots.isEmpty else { return }

            let sortedBids = initialSnapshots.keys.sorted()

            for bid in sortedBids {
                if shouldStop?() == true {
                    break
                }

                // Re-read the latest snapshot for this bid briefly so UI toggles made while another app
                // was restoring are respected.
                guard var snapshot = withFileLock(at: restoreLockFileURL, {
                    loadSnapshotsUnlocked()
                })?[bid] else {
                    continue
                }
                guard !snapshot.explicitlyDisabledAll,
                      !snapshot.lastEnabledPlugIns.isEmpty
                else {
                    continue
                }

                guard let info = inspectInstalledApp(bid: bid) else {
                    continue
                }

                let pathChanged = !snapshot.lastBundlePath.isEmpty && (info.canonicalBundlePath != snapshot.lastBundlePath)
                let shortVerChanged = (snapshot.lastShortVersion != nil && info.shortVersion != nil && snapshot.lastShortVersion != info.shortVersion)
                let buildVerChanged = (snapshot.lastBundleVersion != nil && info.bundleVersion != nil && snapshot.lastBundleVersion != info.bundleVersion)
                let mtimeChanged: Bool = {
                    guard let prevMtime = snapshot.lastExecutableMtime, let currMtime = info.executableMtime else {
                        return false
                    }
                    return abs(currMtime - prevMtime) > 2.0
                }()

                let appWasUpdated = pathChanged || shortVerChanged || buildVerChanged || mtimeChanged

                let liveNames = Set(InjectorV3.main.injectedAssetURLsInBundle(info.bundleURL).map(\.lastPathComponent))
                let missingNames = snapshot.lastEnabledPlugIns.filter { !liveNames.contains($0) }

                // If everything is already injected, just advance stored fingerprint when updated manually.
                if missingNames.isEmpty {
                    if appWasUpdated {
                        snapshot.appName = info.appName
                        snapshot.lastBundlePath = info.canonicalBundlePath
                        snapshot.lastShortVersion = info.shortVersion
                        snapshot.lastBundleVersion = info.bundleVersion
                        snapshot.lastExecutableMtime = info.executableMtime
                        snapshot.lastFailedFingerprint = nil
                        snapshot.lastFailedMessage = nil
                        snapshot.updatedAt = Date()
                        _ = withFileLock(at: restoreLockFileURL) {
                            var all = loadSnapshotsUnlocked()
                            if let current = all[bid], !current.explicitlyDisabledAll {
                                all[bid] = snapshot
                                saveSnapshotsUnlocked(all)
                            }
                        }
                    }
                    continue
                }

                // Only auto-restore when we have positive evidence the app bundle was updated/replaced
                // (never override manual toggles on the exact same bundle).
                guard appWasUpdated else {
                    continue
                }

                let currentFingerprint = info.fingerprint
                if !forceRetryFailed && snapshot.lastFailedFingerprint == currentFingerprint {
                    continue
                }

                let missingSet = Set(missingNames)
                let persistedURLs = InjectorV3.main.persistedAssetURLs(bid: bid)
                    .filter { missingSet.contains($0.lastPathComponent) }

                guard !persistedURLs.isEmpty else {
                    continue
                }

                let targetPluginNames = persistedURLs.map(\.lastPathComponent)
                let displayPluginSummary: String = {
                    if targetPluginNames.count == 1 {
                        return targetPluginNames[0]
                    }
                    return String(
                        format: NSLocalizedString("%d plug-ins", comment: ""),
                        targetPluginNames.count
                    )
                }()

                let recordID = UUID()
                var logFilePath: String?
                do {
                    let injector = try InjectorV3(info.bundleURL)
                    defer {
                        try? FileManager.default.removeItem(at: injector.temporaryDirectoryURL)
                    }

                    do {
                        if injector.appID.isEmpty {
                            injector.appID = bid
                        }
                        if injector.teamID.isEmpty {
                            injector.teamID = info.teamID
                        }

                        // Prefer fresh UserDefaults if available, else fall back to snapshot copies.
                        let defaults = UserDefaults.standard
                        injector.useWeakReference = (defaults.object(forKey: "UseWeakReference-\(bid)") as? Bool) ?? snapshot.useWeakReference
                        injector.preferMainExecutable = (defaults.object(forKey: "PreferMainExecutable-\(bid)") as? Bool) ?? snapshot.preferMainExecutable
                        injector.useFrameworkEnumerationFallback = (defaults.object(forKey: "UseFrameworkEnumerationFallback-\(bid)") as? Bool) ?? snapshot.useFrameworkEnumerationFallback
                        let strategyRaw = defaults.string(forKey: "InjectStrategy-\(bid)") ?? snapshot.injectStrategyRaw
                        injector.injectStrategy = InjectorV3.Strategy(rawValue: strategyRaw) ?? .lexicographic

                        try injector.injectUsingStoredHosts(persistedURLs, shouldPersist: false)
                        logFilePath = persistInjectorLog(from: injector, recordID: recordID)
                    } catch {
                        logFilePath = persistInjectorLog(from: injector, recordID: recordID)
                        throw error
                    }

                    // Re-stat executable mtime AFTER injection so our own binary modification doesn't re-trigger restore.
                    let refreshedInfo = inspectInstalledApp(bid: bid)
                    let postInjectMtime = refreshedInfo?.executableMtime ?? info.executableMtime

                    let now = Date()
                    snapshot.appName = refreshedInfo?.appName ?? info.appName
                    snapshot.lastBundlePath = refreshedInfo?.canonicalBundlePath ?? info.canonicalBundlePath
                    snapshot.lastShortVersion = refreshedInfo?.shortVersion ?? info.shortVersion
                    snapshot.lastBundleVersion = refreshedInfo?.bundleVersion ?? info.bundleVersion
                    snapshot.lastExecutableMtime = postInjectMtime
                    snapshot.lastFailedFingerprint = nil
                    snapshot.lastFailedMessage = nil
                    snapshot.lastRestoredDate = now
                    snapshot.updatedAt = now

                    _ = withFileLock(at: restoreLockFileURL) {
                        var all = loadSnapshotsUnlocked()
                        all[bid] = snapshot
                        saveSnapshotsUnlocked(all)
                    }

                    let verLabel = info.versionDisplay.map { " v\($0)" } ?? ""
                    let msg = String(
                        format: NSLocalizedString("Restored %d plug-in(s) after app update%@", comment: ""),
                        targetPluginNames.count,
                        verLabel
                    )
                    outcomes.append(AppUpdateRestoreOutcome(
                        bid: bid,
                        appName: info.appName,
                        version: info.versionDisplay,
                        restoredPlugIns: targetPluginNames,
                        success: true,
                        message: msg,
                        logFilePath: logFilePath
                    ))
                    newRecords.append(AutoInjectRecord(
                        id: recordID,
                        triggerSource: triggerSource,
                        ruleName: NSLocalizedString("App Update Auto-Restore", comment: ""),
                        fileName: displayPluginSummary,
                        targetBid: bid,
                        targetAppName: info.appName,
                        success: true,
                        message: msg,
                        logFilePath: logFilePath
                    ))

                    if postNotifications {
                        postLocalNotification(
                            title: "✅ " + String(format: NSLocalizedString("Restored %@", comment: ""), info.appName),
                            body: msg
                        )
                    }
                    appendDaemonLog("Restored \(targetPluginNames.count) plug-in(s) for \(info.appName) (\(bid)\(verLabel)) via \(triggerSource.rawValue)")
                } catch {
                    let errMsg = error.localizedDescription
                    snapshot.appName = info.appName
                    snapshot.lastFailedFingerprint = currentFingerprint
                    snapshot.lastFailedMessage = errMsg
                    snapshot.updatedAt = Date()

                    _ = withFileLock(at: restoreLockFileURL) {
                        var all = loadSnapshotsUnlocked()
                        all[bid] = snapshot
                        saveSnapshotsUnlocked(all)
                    }

                    outcomes.append(AppUpdateRestoreOutcome(
                        bid: bid,
                        appName: info.appName,
                        version: info.versionDisplay,
                        restoredPlugIns: [],
                        success: false,
                        message: errMsg,
                        logFilePath: logFilePath
                    ))
                    newRecords.append(AutoInjectRecord(
                        id: recordID,
                        triggerSource: triggerSource,
                        ruleName: NSLocalizedString("App Update Auto-Restore", comment: ""),
                        fileName: displayPluginSummary,
                        targetBid: bid,
                        targetAppName: info.appName,
                        success: false,
                        message: errMsg,
                        logFilePath: logFilePath
                    ))

                    if postNotifications {
                        postLocalNotification(
                            title: "❌ " + String(format: NSLocalizedString("Restore Failed: %@", comment: ""), info.appName),
                            body: errMsg
                        )
                    }
                    appendDaemonLog("Restore FAILED for \(info.appName) (\(bid)): \(errMsg)")
                }
            }
        }

        if !newRecords.isEmpty {
            appendHistoryRecordsCrossProcess(newRecords)
        }

        return outcomes
    }

    // MARK: - Notifications & Lightweight Rolling Log

    static func postLocalNotification(title: String, body: String) {
        guard !CommandLine.arguments.contains(daemonArgument),
              Bundle.main.bundleIdentifier != nil,
              Bundle.main.bundleURL.pathExtension == "app"
        else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "trollfools.restore.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }
    }

    static func appendDaemonLog(_ message: String) {
        daemonLogLock.lock()
        defer { daemonLogLock.unlock() }

        let timestamp = sharedISO8601Formatter.string(from: Date())
        let line = "[\(timestamp)] [pid:\(getpid())] \(message)\n"
        let lineData = Data(line.utf8)
        let url = daemonLogFileURL
        let maxBytes: Int64 = 65536
        let keepTailBytes = 32768

        // Cap daemon log at 64 KB with tail-preserving rotation so recent logs are kept.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > maxBytes
        {
            var rotated = Data()
            if let existing = try? Data(contentsOf: url), existing.count > keepTailBytes {
                var sliceStart = existing.index(existing.endIndex, offsetBy: -keepTailBytes)
                if let nlIndex = existing[sliceStart ..< existing.endIndex].firstIndex(of: 0x0A) {
                    sliceStart = existing.index(after: nlIndex)
                }
                if sliceStart < existing.endIndex {
                    rotated.append(existing[sliceStart ..< existing.endIndex])
                }
            }
            rotated.append(lineData)
            try? rotated.write(to: url, options: .atomic)
            return
        }

        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            try? lineData.write(to: url, options: .atomic)
            return
        }
        defer { close(fd) }

        lineData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }

    private static func uniqueOrdered(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }
}

// MARK: - Daemon Metadata & Lifecycle Controller (Used by UI App)

struct AppUpdateDaemonMetadata: Codable {
    let pid: pid_t
    let executablePath: String
    let startedAt: Date
}

enum AppUpdateDaemonController {
    struct Status: Equatable {
        let isRunning: Bool
        let pid: pid_t?
        let isStaleBinary: Bool
    }

    private static let lifecycleQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.restoreDaemon.lifecycle",
        qos: .utility
    )

    static func currentStatus() -> Status {
        let runningPIDs = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument).map { pid_t($0.int32Value) }
        guard let activePID = runningPIDs.first else {
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }

        var isStale = false
        if let currentExec = Bundle.main.executablePath,
           let meta = readMetadata(),
           meta.pid == activePID
        {
            let currentCanon = AppUpdateRestoreEngine.canonicalPath(for: URL(fileURLWithPath: currentExec))
            let daemonCanon = AppUpdateRestoreEngine.canonicalPath(for: URL(fileURLWithPath: meta.executablePath))
            if currentCanon != daemonCanon {
                isStale = true
            }
        }
        return Status(isRunning: true, pid: activePID, isStaleBinary: isStale)
    }

    @discardableResult
    static func startDaemon() -> Status {
        let existing = currentStatus()
        if existing.isRunning && !existing.isStaleBinary {
            return existing
        }
        if existing.isRunning && existing.isStaleBinary {
            _ = stopDaemonSync()
        }

        guard let execPath = Bundle.main.executablePath else {
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }

        let spawnedPID = TFUtilSpawnDetachedDaemon(execPath, [AppUpdateRestoreEngine.daemonArgument])
        if spawnedPID <= 0 {
            AppUpdateRestoreEngine.appendDaemonLog("Failed to spawn detached daemon from \(execPath)")
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }

        if !Thread.isMainThread {
            // Brief settle so child acquires its lock and writes metadata
            usleep(120_000)
        }
        return currentStatus()
    }

    @discardableResult
    static func stopDaemon() -> Status {
        if Thread.isMainThread {
            let runningPIDs = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument).map { pid_t($0.int32Value) }
            for pid in runningPIDs {
                _ = kill(pid, SIGTERM)
            }
            lifecycleQueue.async {
                _ = stopDaemonSync(sendInitialTerm: false)
            }
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }
        return stopDaemonSync(sendInitialTerm: true)
    }

    static func stopDaemonAsync(completion: ((Status) -> Void)? = nil) {
        lifecycleQueue.async {
            let status = stopDaemonSync(sendInitialTerm: true)
            if let completion {
                DispatchQueue.main.async {
                    completion(status)
                }
            }
        }
    }

    @discardableResult
    private static func stopDaemonSync(sendInitialTerm: Bool = true) -> Status {
        let runningPIDs = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument).map { pid_t($0.int32Value) }
        if sendInitialTerm {
            for pid in runningPIDs {
                _ = kill(pid, SIGTERM)
            }
        }

        if !runningPIDs.isEmpty {
            // Give the daemon generous time to finish any single in-flight app restoration cleanly
            // after observing its atomic `shouldTerminate` flag, avoiding mid-injection SIGKILL.
            let deadline = Date().addingTimeInterval(10.0)
            while Date() < deadline {
                let remaining = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument)
                if remaining.isEmpty {
                    break
                }
                usleep(50_000)
            }
            // Only escalate to SIGKILL if truly wedged beyond the grace window
            let survivors = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument).map { pid_t($0.int32Value) }
            for pid in survivors {
                _ = kill(pid, SIGKILL)
            }
        }

        try? FileManager.default.removeItem(at: AppUpdateRestoreEngine.daemonMetaFileURL)
        return currentStatus()
    }

    @discardableResult
    static func syncWithSettings(enabled: Bool) -> Status {
        if enabled {
            return startDaemon()
        } else {
            return stopDaemon()
        }
    }

    static func readMetadata() -> AppUpdateDaemonMetadata? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: AppUpdateRestoreEngine.daemonMetaFileURL) else {
            return nil
        }
        return try? decoder.decode(AppUpdateDaemonMetadata.self, from: data)
    }

    fileprivate static func writeMetadata(_ meta: AppUpdateDaemonMetadata) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(meta) else { return }
        try? data.write(to: AppUpdateRestoreEngine.daemonMetaFileURL, options: .atomic)
    }
}

// MARK: - Ultra-Low-Power Detached Daemon Process Entry

enum AppUpdateDaemon {
    private static var lockFD: Int32 = -1
    private static var notifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private static var sigTermSource: DispatchSourceSignal?
    private static var sigIntSource: DispatchSourceSignal?
    private static var pendingDebounceWorkItem: DispatchWorkItem?
    private static let terminateLock = NSLock()
    private static var _shouldTerminate = false
    private static let signalQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.restoreDaemon.signal",
        qos: .userInteractive
    )
    private static let workQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.restoreDaemon.work",
        qos: .utility
    )

    private static var shouldTerminate: Bool {
        get {
            terminateLock.lock()
            defer { terminateLock.unlock() }
            return _shouldTerminate
        }
        set {
            terminateLock.lock()
            _shouldTerminate = newValue
            terminateLock.unlock()
        }
    }

    /// Entry point invoked BEFORE UIKit / SwiftUI starts when launched with `--restore-daemon`.
    /// Purely event-driven (kernel Darwin notifyd): 0% idle CPU, 0 polling timers, 0 audio/GPS.
    static func runMainLoop() -> Never {
        _ = setsid()
        signal(SIGPIPE, SIG_IGN)
        TFUtilConfigureLowPowerDaemonMemoryLimit(48)

        // Ensure single daemon instance via exclusive non-blocking flock
        let fd = open(AppUpdateRestoreEngine.daemonLockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            exit(1)
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            exit(0)
        }
        lockFD = fd

        let selfExecPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
        AppUpdateDaemonController.writeMetadata(AppUpdateDaemonMetadata(
            pid: getpid(),
            executablePath: selfExecPath,
            startedAt: Date()
        ))
        AppUpdateRestoreEngine.appendDaemonLog("Daemon started (event-driven low-power mode)")

        // Clean shutdown handlers on a dedicated signal queue so SIGTERM/SIGINT are observed
        // immediately even while `workQueue` is mid-injection; restoration checks `shouldTerminate`
        // between apps and finishes the current app cleanly before exiting.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
        termSrc.setEventHandler {
            requestGracefulShutdown(reason: "SIGTERM")
        }
        termSrc.resume()
        sigTermSource = termSrc

        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
        intSrc.setEventHandler {
            requestGracefulShutdown(reason: "SIGINT")
        }
        intSrc.resume()
        sigIntSource = intSrc

        // Register single kernel-level Darwin notification — process sleeps at 0% CPU until an app installs/updates.
        let status = notify_register_dispatch(
            "com.apple.LaunchServices.ApplicationsChanged",
            &notifyToken,
            workQueue
        ) { _ in
            guard !shouldTerminate else { return }
            scheduleDebouncedCheck(selfExecPath: selfExecPath)
        }

        if status != NOTIFY_STATUS_OK {
            AppUpdateRestoreEngine.appendDaemonLog("Failed to register Darwin notification (status \(status)); exiting")
            shutdown(reason: "notify_register_failed")
        }

        // Release any startup allocations before entering idle kernel wait
        malloc_zone_pressure_relief(nil, 0)

        dispatchMain()
    }

    private static func requestGracefulShutdown(reason: String) {
        shouldTerminate = true
        workQueue.async {
            shutdown(reason: reason)
        }
    }

    private static func scheduleDebouncedCheck(selfExecPath: String) {
        pendingDebounceWorkItem?.cancel()

        // Coalesce rapid App Store installd/lsd bursts (wait 3.5s for final bundle swap to settle)
        let workItem = DispatchWorkItem {
            if shouldTerminate {
                shutdown(reason: "terminated")
            }
            autoreleasepool {
                // Exit cleanly if TrollFools itself was updated/removed (its container path disappeared)
                if !selfExecPath.isEmpty && !FileManager.default.fileExists(atPath: selfExecPath) {
                    shutdown(reason: "executable_replaced")
                }

                let settings = AppUpdateRestoreEngine.loadSettingsFromDisk()
                if !settings.backgroundDaemonEnabled {
                    shutdown(reason: "disabled_in_settings")
                }

                guard settings.autoRestoreOnAppUpdate else {
                    return
                }

                _ = AppUpdateRestoreEngine.checkAndRestoreUpdatedApps(
                    triggerSource: .appUpdateDaemon,
                    forceRetryFailed: false,
                    postNotifications: settings.sendLocalNotification,
                    shouldStop: { shouldTerminate }
                )
            }
            if shouldTerminate {
                shutdown(reason: "terminated_after_restore")
            }
            malloc_zone_pressure_relief(nil, 0)
        }

        pendingDebounceWorkItem = workItem
        workQueue.asyncAfter(deadline: .now() + 3.5, execute: workItem)
    }

    private static func shutdown(reason: String) -> Never {
        pendingDebounceWorkItem?.cancel()
        pendingDebounceWorkItem = nil

        if notifyToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(notifyToken)
            notifyToken = NOTIFY_TOKEN_INVALID
        }

        AppUpdateRestoreEngine.appendDaemonLog("Daemon stopping (\(reason))")
        try? FileManager.default.removeItem(at: AppUpdateRestoreEngine.daemonMetaFileURL)

        if lockFD >= 0 {
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }

        exit(0)
    }
}
