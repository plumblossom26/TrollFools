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
    private static let maxHistoryCount = 60

    static var storageDirectoryURL: URL {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/TrollFools/AutoInject", isDirectory: true)
        if ensureWritableDirectory(preferred) {
            return preferred
        }
        let fallback = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AutoInject", isDirectory: true)
        _ = ensureWritableDirectory(fallback)
        return fallback
    }

    static var restoreStateFileURL: URL { storageDirectoryURL.appendingPathComponent("app-restore-state.json") }
    static var restoreLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".restore.lock") }
    static var historyFileURL: URL { storageDirectoryURL.appendingPathComponent("history.json") }
    static var historyLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".history.lock") }
    static var settingsFileURL: URL { storageDirectoryURL.appendingPathComponent("settings.json") }
    static var daemonLockFileURL: URL { storageDirectoryURL.appendingPathComponent(".daemon.lock") }
    static var daemonMetaFileURL: URL { storageDirectoryURL.appendingPathComponent("daemon.json") }
    static var daemonLogFileURL: URL { storageDirectoryURL.appendingPathComponent("daemon.log") }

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
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            return try body()
        }
        defer { close(fd) }

        let operation = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
        while flock(fd, operation) != 0 {
            if errno == EINTR {
                continue
            }
            if nonBlocking && (errno == EWOULDBLOCK || errno == EAGAIN) {
                return nil
            }
            return try body()
        }
        defer { _ = flock(fd, LOCK_UN) }

        return try body()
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

    static func appendHistoryRecordsCrossProcess(_ newRecords: [AutoInjectRecord]) {
        guard !newRecords.isEmpty else { return }
        _ = withFileLock(at: historyLockFileURL) {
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
        }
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

    /// Scans all tracked apps under an OS-level cross-process file lock, detects App Store updates
    /// (new bundle container UUID / version with missing previously-enabled plug-ins), and restores them.
    static func checkAndRestoreUpdatedApps(
        triggerSource: AutoInjectTriggerSource,
        forceRetryFailed: Bool,
        postNotifications: Bool
    ) -> [AppUpdateRestoreOutcome] {
        var outcomes = [AppUpdateRestoreOutcome]()
        var newRecords = [AutoInjectRecord]()

        _ = withFileLock(at: restoreLockFileURL) {
            var all = loadSnapshotsUnlocked()
            guard !all.isEmpty else { return }

            var didModifySnapshots = false
            let sortedBids = all.keys.sorted()

            for bid in sortedBids {
                guard var snapshot = all[bid],
                      !snapshot.explicitlyDisabledAll,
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
                        all[bid] = snapshot
                        didModifySnapshots = true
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

                var logFilePath: String?
                do {
                    let injector = try InjectorV3(info.bundleURL)
                    logFilePath = injector.latestLogFileURL?.path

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
                    logFilePath = injector.latestLogFileURL?.path ?? logFilePath

                    let now = Date()
                    snapshot.appName = info.appName
                    snapshot.lastBundlePath = info.canonicalBundlePath
                    snapshot.lastShortVersion = info.shortVersion
                    snapshot.lastBundleVersion = info.bundleVersion
                    snapshot.lastExecutableMtime = info.executableMtime
                    snapshot.lastFailedFingerprint = nil
                    snapshot.lastFailedMessage = nil
                    snapshot.lastRestoredDate = now
                    snapshot.updatedAt = now
                    all[bid] = snapshot
                    didModifySnapshots = true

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
                    all[bid] = snapshot
                    didModifySnapshots = true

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

            if didModifySnapshots {
                saveSnapshotsUnlocked(all)
            }
        }

        if !newRecords.isEmpty {
            appendHistoryRecordsCrossProcess(newRecords)
        }

        return outcomes
    }

    // MARK: - Notifications & Lightweight Rolling Log

    static func postLocalNotification(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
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
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] [pid:\(getpid())] \(message)\n"
        let url = daemonLogFileURL
        // Cap daemon log at 64 KB so disk usage stays negligible
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > 65536
        {
            try? Data(line.utf8).write(to: url, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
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
            _ = stopDaemon()
        }

        guard let execPath = Bundle.main.executablePath else {
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }

        let spawnedPID = TFUtilSpawnDetachedDaemon(execPath, [AppUpdateRestoreEngine.daemonArgument])
        if spawnedPID <= 0 {
            AppUpdateRestoreEngine.appendDaemonLog("Failed to spawn detached daemon from \(execPath)")
            return Status(isRunning: false, pid: nil, isStaleBinary: false)
        }

        // Brief settle so child acquires its lock and writes metadata
        usleep(120_000)
        return currentStatus()
    }

    @discardableResult
    static func stopDaemon() -> Status {
        let runningPIDs = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument).map { pid_t($0.int32Value) }
        for pid in runningPIDs {
            _ = kill(pid, SIGTERM)
        }

        if !runningPIDs.isEmpty {
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline {
                let remaining = TFUtilFindDaemonPIDs(AppUpdateRestoreEngine.daemonArgument)
                if remaining.isEmpty {
                    break
                }
                usleep(40_000)
            }
            // Force terminate any stubborn leftover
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
    private static let workQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.restoreDaemon.work",
        qos: .utility
    )

    /// Entry point invoked BEFORE UIKit / SwiftUI starts when launched with `--restore-daemon`.
    /// Purely event-driven (kernel Darwin notifyd): 0% idle CPU, 0 polling timers, 0 audio/GPS.
    static func runMainLoop() -> Never {
        _ = setsid()
        signal(SIGPIPE, SIG_IGN)
        TFUtilConfigureLowPowerDaemonMemoryLimit(48)

        // Ensure single daemon instance via exclusive non-blocking flock
        let fd = open(AppUpdateRestoreEngine.daemonLockFileURL.path, O_CREAT | O_RDWR, 0o644)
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

        // Clean shutdown handlers
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: workQueue)
        termSrc.setEventHandler {
            shutdown(reason: "SIGTERM")
        }
        termSrc.resume()
        sigTermSource = termSrc

        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: workQueue)
        intSrc.setEventHandler {
            shutdown(reason: "SIGINT")
        }
        intSrc.resume()
        sigIntSource = intSrc

        // Register single kernel-level Darwin notification — process sleeps at 0% CPU until an app installs/updates.
        let status = notify_register_dispatch(
            "com.apple.LaunchServices.ApplicationsChanged",
            &notifyToken,
            workQueue
        ) { _ in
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

    private static func scheduleDebouncedCheck(selfExecPath: String) {
        pendingDebounceWorkItem?.cancel()

        // Coalesce rapid App Store installd/lsd bursts (wait 3.5s for final bundle swap to settle)
        let workItem = DispatchWorkItem {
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
                    postNotifications: settings.sendLocalNotification
                )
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
