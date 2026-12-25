//
//  AutoInjectManager.swift
//  TrollFools
//
//  Quick Inject (便捷注入):
//  Strictly manual-only directory check & batch injection engine.
//  Never auto-scans in foreground, never polls in background, never auto-opens apps unexpectedly.
//

import ArArchiveKit
import CocoaLumberjackSwift
import CryptoKit
import Darwin
import Foundation
import SWCompression
import UIKit

final class AutoInjectManager: ObservableObject {
    static let shared = AutoInjectManager()

    struct LaunchTarget: Equatable {
        let bundleID: String
        let appName: String
    }

    struct StatusBanner: Equatable, Identifiable {
        let id: UUID
        let title: String
        let subtitle: String?
        let isError: Bool
        let isRunning: Bool
        let launchTarget: LaunchTarget?
        let countdownSeconds: Int?

        init(
            id: UUID = UUID(),
            title: String,
            subtitle: String? = nil,
            isError: Bool = false,
            isRunning: Bool = false,
            launchTarget: LaunchTarget? = nil,
            countdownSeconds: Int? = nil
        ) {
            self.id = id
            self.title = title
            self.subtitle = subtitle
            self.isError = isError
            self.isRunning = isRunning
            self.launchTarget = launchTarget
            self.countdownSeconds = countdownSeconds
        }
    }

    struct FolderPreviewInfo: Equatable {
        let isAccessible: Bool
        let isUsingBookmark: Bool
        let totalVisibleItems: Int
        let matchedFiles: [String]
        let newFilesCount: Int
        let hasDebFiles: Bool
        let hasNonDebFiles: Bool
        let errorMessage: String?
    }

    @Published var rules: [AutoInjectRule] = []
    @Published var settings: AutoInjectSettings = AutoInjectSettings()
    @Published var history: [AutoInjectRecord] = []
    @Published private(set) var trackedRestoreApps: [AppUpdateRestoreSnapshot] = []

    @Published private(set) var isScanning: Bool = false
    @Published private(set) var isInjecting: Bool = false
    @Published var activeBanner: StatusBanner? = nil
    @Published private(set) var presentedQuickInjectSheetCount: Int = 0

    static let supportedPluginExtensions: Set<String> = ["dylib", "deb", "zip", "framework", "bundle"]
    private static let fileCoordinationTimeoutSeconds: TimeInterval = 25.0
    private static let previewCoordinationTimeoutSeconds: TimeInterval = 8.0

    private let workQueue = DispatchQueue(label: "wiki.qaq.TrollFools.quickInject.work", qos: .userInitiated)
    private let historyIOQueue = DispatchQueue(label: "wiki.qaq.TrollFools.quickInject.historyIO", qos: .utility)
    private let previewQueue = DispatchQueue(label: "wiki.qaq.TrollFools.quickInject.preview", qos: .utility)
    private let timeoutQueue = DispatchQueue(label: "wiki.qaq.TrollFools.quickInject.timeout", qos: .utility)

    private var bannerDismissWorkItem: DispatchWorkItem?
    private var launchCountdownTimer: DispatchSourceTimer?

    private let executionLock = NSLock()
    private var isBusyRunning: Bool = false
    private var isCancelRequested: Bool = false
    private var activeFileCoordinator: NSFileCoordinator?

    private let historyGenerationLock = NSLock()
    private var historyGeneration: UInt64 = 0

    private var storageDirectoryURL: URL { AppUpdateRestoreEngine.storageDirectoryURL }
    private var rulesFileURL: URL { storageDirectoryURL.appendingPathComponent("rules.json") }
    private var settingsFileURL: URL { storageDirectoryURL.appendingPathComponent("settings.json") }
    private var historyFileURL: URL { storageDirectoryURL.appendingPathComponent("history.json") }

    private var stagingRootURL: URL {
        let url = InjectorV3.temporaryRoot.appendingPathComponent("QuickInjectStaging", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private init() {
        loadPersistedState()
        // Always stop any legacy background daemon from older builds (even if `backgroundDaemonEnabled`
        // was left `true` in settings.json from an older build that exposed a daemon toggle).
        workQueue.async {
            _ = AppUpdateDaemonController.stopDaemon()
        }
    }

    // MARK: - Persistence

    private func loadPersistedState() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: rulesFileURL),
           let decoded = try? decoder.decode([AutoInjectRule].self, from: data)
        {
            rules = decoded
            migrateRulesIfNeeded()
        }

        var shouldSaveSettings = false
        if let data = try? Data(contentsOf: settingsFileURL),
           let decoded = try? decoder.decode(AutoInjectSettings.self, from: data)
        {
            settings = decoded
            if settings.backgroundDaemonEnabled
                || settings.autoScanOnForeground
                || settings.foregroundPollingEnabled
                || settings.httpServerEnabled
                || settings.autoRememberOnInject
            {
                shouldSaveSettings = true
            }
        }
        // Force-disable legacy automatic triggers and background daemon so nothing ever runs behind the user's back.
        settings.autoScanOnForeground = false
        settings.foregroundPollingEnabled = false
        settings.httpServerEnabled = false
        settings.autoRememberOnInject = false
        settings.backgroundDaemonEnabled = false
        if shouldSaveSettings {
            saveSettings()
        }

        reloadHistoryFromDiskAsync()
    }

    private func nextHistoryGeneration() -> UInt64 {
        historyGenerationLock.lock()
        historyGeneration &+= 1
        let gen = historyGeneration
        historyGenerationLock.unlock()
        return gen
    }

    private func currentHistoryGeneration() -> UInt64 {
        historyGenerationLock.lock()
        let gen = historyGeneration
        historyGenerationLock.unlock()
        return gen
    }

    private func reloadHistoryFromDiskAsync() {
        let gen = currentHistoryGeneration()
        historyIOQueue.async { [weak self] in
            guard let self else { return }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let loaded: [AutoInjectRecord]? = AppUpdateRestoreEngine.withFileLock(
                at: AppUpdateRestoreEngine.historyLockFileURL
            ) {
                guard let data = try? Data(contentsOf: self.historyFileURL) else { return nil }
                return try? decoder.decode([AutoInjectRecord].self, from: data)
            } ?? nil

            guard let loaded else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentHistoryGeneration() == gen else { return }
                self.history = loaded
            }
        }
    }

    private func migrateRulesIfNeeded() {
        var didChange = false
        let migratedKey = "QuickInjectMigratedDisableRelaunchV1"
        let shouldDisableLegacyRelaunch = !UserDefaults.standard.bool(forKey: migratedKey)

        for idx in rules.indices {
            // One-time migration from legacy Auto Inject: turn off relaunchAfterInject so existing rules never unexpectedly open apps.
            if shouldDisableLegacyRelaunch && rules[idx].relaunchAfterInject {
                rules[idx].relaunchAfterInject = false
                didChange = true
            }
            if rules[idx].sourceKind == .folder, !rules[idx].sourcePath.isEmpty {
                let ext = URL(fileURLWithPath: rules[idx].sourcePath).pathExtension.lowercased()
                if Self.supportedPluginExtensions.contains(ext) {
                    rules[idx].sourcePath = URL(fileURLWithPath: rules[idx].sourcePath).deletingLastPathComponent().path
                    rules[idx].bookmarkData = nil
                    didChange = true
                }
            }
        }
        if shouldDisableLegacyRelaunch {
            UserDefaults.standard.set(true, forKey: migratedKey)
        }
        if didChange {
            saveRules()
        }
    }

    private func saveRules() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(rules) else { return }
        try? data.write(to: rulesFileURL, options: .atomic)
    }

    private func saveSettings() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(settings) else { return }
        try? data.write(to: settingsFileURL, options: .atomic)
    }

    // MARK: - Compatibility Hooks (No-Op for Auto-Creation)

    func captureBookmarks(for urls: [URL]) {
        // Bookmarks for Quick Inject folders are captured directly when the user picks a folder in Quick Inject.
        _ = urls
    }

    func refreshRestoreStateAsync() {
        workQueue.async { [weak self] in
            guard let self else { return }
            let snapshots = AppUpdateRestoreEngine.loadSnapshots()
            DispatchQueue.main.async {
                self.trackedRestoreApps = snapshots
            }
        }
    }

    func handleIncomingURL(_ url: URL) -> Bool {
        // Manual Quick Inject does not auto-execute via external URL scheme triggers.
        _ = url
        return false
    }

    // MARK: - Rule CRUD

    static func canonicalPath(for path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return AppUpdateRestoreEngine.canonicalPath(for: URL(fileURLWithPath: trimmed))
    }

    static func resolvedBookmarkCanonicalPath(from bookmarkData: Data?) -> String? {
        guard let bookmarkData else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        return AppUpdateRestoreEngine.canonicalPath(for: url)
    }

    func upsertRule(_ rule: AutoInjectRule) {
        var sanitized = rule
        sanitized.sourceKind = sanitized.sourceKind == .file ? .file : .folder
        sanitized.sourcePath = sanitized.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)

        if sanitized.sourceKind == .folder, !sanitized.sourcePath.isEmpty {
            let url = URL(fileURLWithPath: sanitized.sourcePath)
            let ext = url.pathExtension.lowercased()
            if Self.supportedPluginExtensions.contains(ext) {
                sanitized.sourcePath = url.deletingLastPathComponent().path
                sanitized.bookmarkData = nil
            }
        }

        // Clear stale bookmarkData whenever `sourcePath` was manually edited away from the bookmarked path.
        if let bookmark = sanitized.bookmarkData {
            let desiredCanon = Self.canonicalPath(for: sanitized.sourcePath)
            if desiredCanon.isEmpty {
                sanitized.bookmarkData = nil
            } else if let existing = rules.first(where: { $0.id == sanitized.id }),
                      Self.canonicalPath(for: existing.sourcePath) != desiredCanon,
                      existing.bookmarkData == bookmark
            {
                sanitized.bookmarkData = nil
            } else if let bookmarkCanon = Self.resolvedBookmarkCanonicalPath(from: bookmark),
                      bookmarkCanon != desiredCanon
            {
                sanitized.bookmarkData = nil
            }
        }

        if let index = rules.firstIndex(where: { $0.id == sanitized.id }) {
            rules[index] = sanitized
        } else {
            rules.insert(sanitized, at: 0)
        }
        saveRules()
    }

    @discardableResult
    func quickAddFolderRule(
        for targetBid: String,
        appName: String,
        folderURL: URL,
        bookmarkData: Data?,
        filenamePattern: String = ""
    ) -> AutoInjectRule {
        let path = folderURL.standardizedFileURL.path
        let canonical = AppUpdateRestoreEngine.canonicalPath(for: folderURL)
        let folderName = folderURL.lastPathComponent

        if let idx = rules.firstIndex(where: {
            $0.targetBundleIDs == [targetBid] &&
                $0.sourceKind == .folder &&
                Self.canonicalPath(for: $0.sourcePath) == canonical &&
                $0.filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines) == filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines)
        }) {
            var existing = rules[idx]
            existing.isEnabled = true
            if let bookmarkData { existing.bookmarkData = bookmarkData }
            existing.lastErrorMessage = nil
            rules[idx] = existing
            saveRules()
            return existing
        }

        let rule = AutoInjectRule(
            name: "\(appName) · \(folderName)",
            isEnabled: true,
            sourceKind: .folder,
            sourcePath: path,
            bookmarkData: bookmarkData,
            filenamePattern: filenamePattern,
            useSubfolderAsBundleID: false,
            targetBundleIDs: [targetBid],
            hostOverride: .followAppSettings,
            replaceExisting: true,
            relaunchAfterInject: false,
            autoCreated: false
        )
        rules.insert(rule, at: 0)
        saveRules()
        return rule
    }

    func deleteRule(id: UUID) {
        rules.removeAll { $0.id == id }
        saveRules()
    }

    func toggleRuleEnabled(id: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].isEnabled.toggle()
        saveRules()
    }

    func clearRuleInjectedHistory(id: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].resetInjectedHistory()
        saveRules()
    }

    func clearHistory() {
        let gen = nextHistoryGeneration()
        let clearUI: () -> Void = { [weak self] in
            self?.history.removeAll()
        }
        if Thread.isMainThread {
            clearUI()
        } else {
            DispatchQueue.main.async(execute: clearUI)
        }

        historyIOQueue.async { [weak self] in
            guard let self else { return }
            guard self.currentHistoryGeneration() == gen else { return }
            _ = AppUpdateRestoreEngine.withFileLock(at: AppUpdateRestoreEngine.historyLockFileURL) {
                guard self.currentHistoryGeneration() == gen else { return }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                encoder.dateEncodingStrategy = .iso8601
                if let data = try? encoder.encode([AutoInjectRecord]()) {
                    try? data.write(to: self.historyFileURL, options: .atomic)
                }
                AppUpdateRestoreEngine.clearPersistentLogs()
            }
        }
    }

    func rules(targeting bid: String) -> [AutoInjectRule] {
        rules.filter { $0.targetBundleIDs.contains(bid) }
    }

    // MARK: - Inline Folder Preview (Async, Non-Blocking)

    func previewFolder(
        sourcePath: String,
        bookmarkData: Data?,
        pattern: String,
        rule: AutoInjectRule,
        completion: @escaping (FolderPreviewInfo) -> Void
    ) {
        let trimmedPath = sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty || bookmarkData != nil else {
            DispatchQueue.main.async {
                completion(FolderPreviewInfo(
                    isAccessible: false,
                    isUsingBookmark: false,
                    totalVisibleItems: 0,
                    matchedFiles: [],
                    newFilesCount: 0,
                    hasDebFiles: false,
                    hasNonDebFiles: false,
                    errorMessage: NSLocalizedString("No folder or file path configured.", comment: "")
                ))
            }
            return
        }

        var previewRule = rule
        previewRule.sourcePath = trimmedPath
        previewRule.bookmarkData = bookmarkData
        previewRule.filenamePattern = pattern

        previewQueue.async { [weak self] in
            guard let self else { return }
            let info = self.computeFolderPreviewSync(rule: previewRule)
            DispatchQueue.main.async {
                completion(info)
            }
        }
    }

    private func computeFolderPreviewSync(rule: AutoInjectRule) -> FolderPreviewInfo {
        guard let resolved = resolveRuleSourceURL(rule) else {
            return FolderPreviewInfo(
                isAccessible: false,
                isUsingBookmark: false,
                totalVisibleItems: 0,
                matchedFiles: [],
                newFilesCount: 0,
                hasDebFiles: false,
                hasNonDebFiles: false,
                errorMessage: NSLocalizedString("No folder or file path configured.", comment: "")
            )
        }

        let sourceURL = resolved.url
        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        var isDirObjC: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDirObjC)
        let isDirectory: Bool = {
            if exists { return isDirObjC.boolValue }
            if let vals = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]), let dir = vals.isDirectory {
                return dir
            }
            return rule.sourceKind == .folder
        }()

        if !isDirectory {
            if exists {
                let name = sourceURL.lastPathComponent
                let ext = sourceURL.pathExtension.lowercased()
                let isSupported = Self.supportedPluginExtensions.contains(ext)
                let isNew = rule.injectedHashByFileName[name] == nil ? 1 : 0
                return FolderPreviewInfo(
                    isAccessible: true,
                    isUsingBookmark: resolved.usedBookmark,
                    totalVisibleItems: 1,
                    matchedFiles: isSupported ? [name] : [],
                    newFilesCount: isSupported ? isNew : 0,
                    hasDebFiles: ext == "deb",
                    hasNonDebFiles: isSupported && ext != "deb",
                    errorMessage: isSupported ? nil : String(
                        format: NSLocalizedString("Unsupported file type: %@", comment: ""),
                        name
                    )
                )
            } else {
                return FolderPreviewInfo(
                    isAccessible: false,
                    isUsingBookmark: resolved.usedBookmark,
                    totalVisibleItems: 0,
                    matchedFiles: [],
                    newFilesCount: 0,
                    hasDebFiles: false,
                    hasNonDebFiles: false,
                    errorMessage: String(
                        format: NSLocalizedString("Unable to read plug-in file: %@", comment: ""),
                        sourceURL.lastPathComponent
                    )
                )
            }
        }

        let listing = scanDirectoryListing(
            in: sourceURL,
            pattern: rule.filenamePattern,
            timeout: Self.previewCoordinationTimeoutSeconds,
            trackAsActive: false
        )
        if listing.timedOut {
            return FolderPreviewInfo(
                isAccessible: false,
                isUsingBookmark: resolved.usedBookmark,
                totalVisibleItems: 0,
                matchedFiles: [],
                newFilesCount: 0,
                hasDebFiles: false,
                hasNonDebFiles: false,
                errorMessage: NSLocalizedString("Timed out accessing folder. Check your SMB or iCloud connection.", comment: "")
            )
        }
        if let dirError = listing.error, listing.candidates.isEmpty && listing.totalVisibleItems == 0 {
            return FolderPreviewInfo(
                isAccessible: false,
                isUsingBookmark: resolved.usedBookmark,
                totalVisibleItems: 0,
                matchedFiles: [],
                newFilesCount: 0,
                hasDebFiles: false,
                hasNonDebFiles: false,
                errorMessage: String(
                    format: NSLocalizedString("Unable to read folder: %@", comment: ""),
                    dirError.localizedDescription
                )
            )
        }

        let matchedNames = listing.candidates.map(\.lastPathComponent)
        let hasDeb = matchedNames.contains { URL(fileURLWithPath: $0).pathExtension.lowercased() == "deb" }
        let hasNonDeb = matchedNames.contains {
            let ext = URL(fileURLWithPath: $0).pathExtension.lowercased()
            return Self.supportedPluginExtensions.contains(ext) && ext != "deb"
        }

        // Estimate new families without downloading/hashing files during preview
        var seenFamilies = Set<String>()
        var estimatedNew = 0
        for name in matchedNames {
            let derived = Self.deriveSmartFilenamePattern(from: name)
            let key = derived.contains("*") ? "family:\(derived.lowercased())" : "exact:\(name.lowercased())"
            if seenFamilies.insert(key).inserted {
                if rule.injectedHashByFileName[name] == nil {
                    estimatedNew += 1
                }
            }
        }

        return FolderPreviewInfo(
            isAccessible: true,
            isUsingBookmark: resolved.usedBookmark,
            totalVisibleItems: listing.totalVisibleItems,
            matchedFiles: matchedNames,
            newFilesCount: estimatedNew,
            hasDebFiles: hasDeb,
            hasNonDebFiles: hasNonDeb,
            errorMessage: nil
        )
    }

    // MARK: - Banner & App Launch Toast

    func beginQuickInjectSheetPresentation() {
        DispatchQueue.main.async { [weak self] in
            self?.presentedQuickInjectSheetCount += 1
        }
    }

    func endQuickInjectSheetPresentation() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentedQuickInjectSheetCount = max(0, self.presentedQuickInjectSheetCount - 1)
        }
    }

    private func cancelLaunchCountdownTimerOnMain() {
        launchCountdownTimer?.cancel()
        launchCountdownTimer = nil
    }

    private func showBanner(
        title: String,
        subtitle: String? = nil,
        isError: Bool = false,
        isRunning: Bool = false,
        launchTarget: LaunchTarget? = nil,
        countdownSeconds: Int? = nil,
        autoDismiss: Bool = true,
        autoDismissAfter: TimeInterval = 4.5
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bannerDismissWorkItem?.cancel()
            self.cancelLaunchCountdownTimerOnMain()
            let banner = StatusBanner(
                title: title,
                subtitle: subtitle,
                isError: isError,
                isRunning: isRunning,
                launchTarget: launchTarget,
                countdownSeconds: countdownSeconds
            )
            self.activeBanner = banner
            if autoDismiss && !isRunning && countdownSeconds == nil {
                let item = DispatchWorkItem { [weak self] in
                    if self?.activeBanner?.id == banner.id {
                        self?.activeBanner = nil
                    }
                }
                self.bannerDismissWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + autoDismissAfter, execute: item)
            }
        }
    }

    private func showLaunchCountdownBanner(title: String, target: LaunchTarget, seconds: Int = 3) {
        let initialSeconds = max(1, seconds)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.bannerDismissWorkItem?.cancel()
            self.cancelLaunchCountdownTimerOnMain()

            let bannerID = UUID()
            var remaining = initialSeconds

            func publishCountdown(_ secs: Int) {
                let subtitle = String(
                    format: NSLocalizedString("Opening %@ in %ds…", comment: ""),
                    target.appName,
                    secs
                )
                self.activeBanner = StatusBanner(
                    id: bannerID,
                    title: title,
                    subtitle: subtitle,
                    isError: false,
                    isRunning: false,
                    launchTarget: target,
                    countdownSeconds: secs
                )
            }

            publishCountdown(remaining)

            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                guard self.activeBanner?.id == bannerID else {
                    self.cancelLaunchCountdownTimerOnMain()
                    return
                }
                remaining -= 1
                if remaining <= 0 {
                    self.cancelLaunchCountdownTimerOnMain()
                    self.activeBanner = nil
                    if UIApplication.shared.applicationState == .active {
                        self.openApplication(bundleID: target.bundleID)
                    }
                } else {
                    publishCountdown(remaining)
                }
            }
            self.launchCountdownTimer = timer
            timer.resume()
        }
    }

    func openApplication(bundleID: String) {
        let openBlock: () -> Void = {
            _ = LSApplicationWorkspace.default().openApplication(withBundleID: bundleID)
        }
        if Thread.isMainThread {
            openBlock()
        } else {
            DispatchQueue.main.async(execute: openBlock)
        }
    }

    func openBannerTargetNow() {
        let execute = { [weak self] in
            guard let self, let target = self.activeBanner?.launchTarget else { return }
            self.bannerDismissWorkItem?.cancel()
            self.cancelLaunchCountdownTimerOnMain()
            self.activeBanner = nil
            self.openApplication(bundleID: target.bundleID)
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }

    func cancelPendingLaunch() {
        let execute = { [weak self] in
            guard let self, let current = self.activeBanner else { return }
            self.bannerDismissWorkItem?.cancel()
            self.cancelLaunchCountdownTimerOnMain()
            let updated = StatusBanner(
                id: current.id,
                title: current.title,
                subtitle: NSLocalizedString("Auto-open cancelled", comment: ""),
                isError: false,
                isRunning: false,
                launchTarget: current.launchTarget,
                countdownSeconds: nil
            )
            self.activeBanner = updated
            let item = DispatchWorkItem { [weak self] in
                if self?.activeBanner?.id == updated.id {
                    self?.activeBanner = nil
                }
            }
            self.bannerDismissWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: item)
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }

    func dismissBanner() {
        let execute = { [weak self] in
            guard let self else { return }
            self.bannerDismissWorkItem?.cancel()
            self.cancelLaunchCountdownTimerOnMain()
            self.activeBanner = nil
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }

    // MARK: - Execution Slot & Cancellation

    private func tryAcquireExecutionSlot() -> Bool {
        executionLock.lock()
        defer { executionLock.unlock() }
        if isBusyRunning {
            return false
        }
        isBusyRunning = true
        isCancelRequested = false
        return true
    }

    private func releaseExecutionSlot() {
        executionLock.lock()
        isBusyRunning = false
        isCancelRequested = false
        activeFileCoordinator = nil
        executionLock.unlock()
    }

    private func isRunCancelled() -> Bool {
        executionLock.lock()
        let cancelled = isCancelRequested
        executionLock.unlock()
        return cancelled
    }

    func cancelCurrentRun() {
        executionLock.lock()
        guard isBusyRunning else {
            executionLock.unlock()
            return
        }
        isCancelRequested = true
        let coordinator = activeFileCoordinator
        executionLock.unlock()

        coordinator?.cancel()

        showBanner(
            title: NSLocalizedString("Cancelling Quick Inject…", comment: ""),
            subtitle: nil,
            isError: false,
            isRunning: true,
            autoDismiss: false
        )
    }

    private final class CoordinatorTimeoutBox {
        private let lock = NSLock()
        private var _timedOut = false
        private var _finished = false

        var timedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _timedOut
        }

        func markTimedOutIfNotFinished() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !_finished else { return false }
            _timedOut = true
            return true
        }

        func markFinished() {
            lock.lock()
            _finished = true
            lock.unlock()
        }
    }

    private func runWithFileCoordinator<T>(
        timeout: TimeInterval = fileCoordinationTimeoutSeconds,
        trackAsActive: Bool = true,
        _ body: (NSFileCoordinator) -> T
    ) -> (result: T?, timedOut: Bool, cancelled: Bool) {
        if trackAsActive && isRunCancelled() {
            return (nil, false, true)
        }

        let coordinator = NSFileCoordinator()
        if trackAsActive {
            executionLock.lock()
            if isCancelRequested {
                executionLock.unlock()
                return (nil, false, true)
            }
            activeFileCoordinator = coordinator
            executionLock.unlock()
        }

        let timeoutBox = CoordinatorTimeoutBox()
        let timeoutItem = DispatchWorkItem {
            if timeoutBox.markTimedOutIfNotFinished() {
                coordinator.cancel()
            }
        }
        timeoutQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)

        let value = body(coordinator)

        timeoutBox.markFinished()
        timeoutItem.cancel()

        if trackAsActive {
            executionLock.lock()
            if activeFileCoordinator === coordinator {
                activeFileCoordinator = nil
            }
            executionLock.unlock()
        }

        let cancelled = trackAsActive && isRunCancelled()
        return (value, timeoutBox.timedOut, cancelled)
    }

    // MARK: - Manual Check & Batch Inject (ONLY triggered by user tap)

    func manualCheckAndInjectAll(
        ruleIDs: [UUID]? = nil,
        force: Bool = false,
        preferredLaunchBundleID: String? = nil,
        restrictToBundleID: String? = nil,
        completion: ((AutoInjectBatchResponse) -> Void)? = nil
    ) {
        let targetIDs: [UUID] = {
            let resolve: () -> [UUID] = {
                if let ruleIDs {
                    return ruleIDs
                }
                return self.rules
                    .filter { $0.isEnabled && !$0.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .map(\.id)
            }
            return Thread.isMainThread ? resolve() : DispatchQueue.main.sync(execute: resolve)
        }()

        guard !targetIDs.isEmpty else {
            let msg = NSLocalizedString("No enabled Quick Inject rules.", comment: "")
            showBanner(title: NSLocalizedString("Quick Inject", comment: ""), subtitle: msg)
            DispatchQueue.main.async {
                completion?(AutoInjectBatchResponse(ok: true, message: msg, results: []))
            }
            return
        }

        guard tryAcquireExecutionSlot() else {
            let msg = NSLocalizedString("Quick Inject is already running…", comment: "")
            showBanner(
                title: msg,
                subtitle: nil,
                isError: false,
                isRunning: true,
                autoDismiss: false
            )
            DispatchQueue.main.async {
                completion?(AutoInjectBatchResponse(ok: false, message: msg, results: []))
            }
            return
        }

        let effectivePreferredLaunchBid = preferredLaunchBundleID ?? restrictToBundleID

        workQueue.async { [weak self] in
            guard let self else { return }
            let bgTask = self.beginProtectedJob()
            defer {
                self.releaseExecutionSlot()
                self.endProtectedJob(bgTask)
            }

            DispatchQueue.main.async { self.isScanning = true }
            defer { DispatchQueue.main.async { self.isScanning = false } }

            self.showBanner(
                title: NSLocalizedString("Checking for new plug-ins…", comment: ""),
                subtitle: nil,
                isError: false,
                isRunning: true,
                autoDismiss: false
            )

            var allOutcomes = [AutoInjectTargetOutcome]()
            var injectedFilesTotal = 0
            var firstError: String?
            var firstInfo: String?
            var bidToRelaunchAtEnd: String?
            var wasCancelled = false

            for ruleID in targetIDs {
                if self.isRunCancelled() {
                    wasCancelled = true
                    break
                }
                let res = self.executeRuleCheckAndInjectSync(
                    ruleID: ruleID,
                    force: force,
                    preferredLaunchBundleID: effectivePreferredLaunchBid,
                    restrictToBundleID: restrictToBundleID
                )
                allOutcomes.append(contentsOf: res.outcomes)
                injectedFilesTotal += res.injectedFileCount
                if firstError == nil, let err = res.errorMessage {
                    firstError = err
                }
                if firstInfo == nil, let info = res.infoMessage {
                    firstInfo = info
                }
                if let launchBid = res.relaunchBid,
                   bidToRelaunchAtEnd == nil || launchBid == effectivePreferredLaunchBid
                {
                    bidToRelaunchAtEnd = launchBid
                }
                if res.wasCancelled || self.isRunCancelled() {
                    wasCancelled = true
                    break
                }
            }

            if wasCancelled {
                let msg = NSLocalizedString("Quick Inject cancelled.", comment: "")
                self.showBanner(
                    title: NSLocalizedString("Quick Inject Cancelled", comment: ""),
                    subtitle: allOutcomes.isEmpty ? nil : String(
                        format: NSLocalizedString("Completed %d target(s) before cancelling.", comment: ""),
                        allOutcomes.filter(\.success).count
                    ),
                    isError: false,
                    autoDismissAfter: 3.0
                )
                let batch = AutoInjectBatchResponse(ok: false, message: msg, results: allOutcomes)
                DispatchQueue.main.async {
                    completion?(batch)
                }
                return
            }

            let allSucceeded = allOutcomes.allSatisfy(\.success) && firstError == nil
            let summaryMessage: String

            if allOutcomes.isEmpty {
                if let firstError {
                    summaryMessage = firstError
                    self.showBanner(
                        title: NSLocalizedString("Quick Inject Failed", comment: ""),
                        subtitle: firstError,
                        isError: true
                    )
                } else {
                    summaryMessage = firstInfo ?? NSLocalizedString("No new matching plug-ins found.", comment: "")
                    self.showBanner(
                        title: NSLocalizedString("Already Up to Date", comment: ""),
                        subtitle: summaryMessage,
                        isError: false
                    )
                }
            } else if allSucceeded {
                if injectedFilesTotal == 0 {
                    summaryMessage = allOutcomes.first?.message
                        ?? firstInfo
                        ?? NSLocalizedString("No new matching plug-ins found.", comment: "")
                    self.showBanner(
                        title: NSLocalizedString("Already Up to Date", comment: ""),
                        subtitle: summaryMessage,
                        isError: false
                    )
                } else {
                    let injectedOutcomes = allOutcomes.filter { $0.success && !$0.injectedAssets.isEmpty }
                    let displayOutcomes = injectedOutcomes.isEmpty ? allOutcomes : injectedOutcomes
                    let uniqueApps = self.uniqueOrdered(displayOutcomes.map(\.appName))
                    let title = injectedFilesTotal == 1
                        ? String(format: NSLocalizedString("Injected %@", comment: ""), displayOutcomes.first?.fileName ?? "")
                        : String(format: NSLocalizedString("Injected %d plug-in(s)", comment: ""), injectedFilesTotal)
                    let subtitle = String(format: NSLocalizedString("Target: %@", comment: ""), uniqueApps.joined(separator: ", "))
                    summaryMessage = "\(title) (\(subtitle))"

                    let preferredOutcome = effectivePreferredLaunchBid.flatMap { bid in
                        displayOutcomes.first(where: { $0.success && $0.bundleId == bid })
                    }
                    let relaunchOutcome = bidToRelaunchAtEnd.flatMap { bid in
                        displayOutcomes.first(where: { $0.success && $0.bundleId == bid })
                    }
                    // Countdown must open the relaunch bid. Otherwise prefer the app the user long-pressed or focused.
                    let launchOutcome = relaunchOutcome ?? preferredOutcome ?? displayOutcomes.first(where: \.success)
                    let launchTarget = launchOutcome.map {
                        LaunchTarget(bundleID: $0.bundleId, appName: $0.appName)
                    }

                    if bidToRelaunchAtEnd != nil, let launchTarget {
                        self.showLaunchCountdownBanner(title: title, target: launchTarget, seconds: 3)
                    } else {
                        self.showBanner(
                            title: title,
                            subtitle: subtitle,
                            isError: false,
                            launchTarget: launchTarget,
                            autoDismissAfter: 6.5
                        )
                    }
                }
            } else {
                let okCount = allOutcomes.filter(\.success).count
                let failCount = allOutcomes.count - okCount
                let errorDetail = firstError ?? allOutcomes.first(where: { !$0.success })?.message ?? NSLocalizedString("Quick Inject Failed", comment: "")

                if okCount > 0 {
                    if failCount > 0 {
                        summaryMessage = String(
                            format: NSLocalizedString("%d succeeded, %d failed: %@", comment: ""),
                            okCount, failCount, errorDetail
                        )
                    } else {
                        summaryMessage = String(
                            format: NSLocalizedString("%d succeeded, error: %@", comment: ""),
                            okCount, errorDetail
                        )
                    }
                } else {
                    summaryMessage = errorDetail
                }

                self.showBanner(
                    title: NSLocalizedString("Quick Inject Failed", comment: ""),
                    subtitle: summaryMessage,
                    isError: true,
                    autoDismissAfter: 6.0
                )
            }

            let batch = AutoInjectBatchResponse(ok: allSucceeded, message: summaryMessage, results: allOutcomes)
            DispatchQueue.main.async {
                completion?(batch)
            }
        }
    }

    func scanRule(
        id: UUID,
        force: Bool = false,
        preferredLaunchBundleID: String? = nil,
        restrictToBundleID: String? = nil,
        completion: ((AutoInjectBatchResponse) -> Void)? = nil
    ) {
        manualCheckAndInjectAll(
            ruleIDs: [id],
            force: force,
            preferredLaunchBundleID: preferredLaunchBundleID,
            restrictToBundleID: restrictToBundleID,
            completion: completion
        )
    }

    // MARK: - Single Rule Execution (Supports 1 or Multiple New Matching Files)

    private struct RuleExecutionResult {
        var outcomes: [AutoInjectTargetOutcome] = []
        var injectedFileCount: Int = 0
        var errorMessage: String? = nil
        var infoMessage: String? = nil
        var relaunchBid: String? = nil
        var wasCancelled: Bool = false
    }

    private struct StagedCandidate {
        let originalURL: URL
        let stagedURL: URL
        let fileName: String
        let hash: String
        let effectiveDate: Date
        let familyKey: String?
        let supersededSiblings: [(fileName: String, hash: String)]
    }

    private struct DirectoryScanListing {
        var candidates: [URL]
        var candidateDatesByPath: [String: Date] = [:]
        var totalVisibleItems: Int
        var sampleFileName: String?
        var error: Error?
        var timedOut: Bool = false
        var cancelled: Bool = false
    }

    private func executeRuleCheckAndInjectSync(
        ruleID: UUID,
        force: Bool,
        preferredLaunchBundleID: String? = nil,
        restrictToBundleID: String? = nil
    ) -> RuleExecutionResult {
        guard !isRunCancelled() else {
            return RuleExecutionResult(wasCancelled: true)
        }

        guard let rule: AutoInjectRule = DispatchQueue.main.sync(execute: {
            self.rules.first(where: { $0.id == ruleID })
        }) else {
            return RuleExecutionResult(errorMessage: NSLocalizedString("Rule not found.", comment: ""))
        }

        // Fast skip if this rule has explicit targets and doesn't include `restrictToBundleID`.
        if let restrictBid = restrictToBundleID,
           !rule.targetBundleIDs.isEmpty,
           !rule.targetBundleIDs.contains(restrictBid)
        {
            return RuleExecutionResult()
        }

        guard let resolved = resolveRuleSourceURL(rule) else {
            let msg = NSLocalizedString("No folder or file path configured.", comment: "")
            updateRuleError(ruleID: rule.id, message: msg)
            return RuleExecutionResult(errorMessage: msg)
        }

        if let refreshedBookmark = resolved.refreshedBookmark {
            let originalSourcePath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      let idx = self.rules.firstIndex(where: { $0.id == rule.id }),
                      self.rules[idx].sourcePath.trimmingCharacters(in: .whitespacesAndNewlines) == originalSourcePath
                else { return }
                self.rules[idx].bookmarkData = refreshedBookmark
                self.saveRules()
            }
        }

        let sourceURL = resolved.url
        let didStartAccessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        // Determine if sourceURL is a directory or a single file
        var isDirObjC: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDirObjC)
        let isDirectory: Bool = {
            if exists { return isDirObjC.boolValue }
            if let vals = try? sourceURL.resourceValues(forKeys: [.isDirectoryKey]), let dir = vals.isDirectory {
                return dir
            }
            return rule.sourceKind == .folder
        }()

        let matchedURLs: [URL]
        var candidateDatesByPath = [String: Date]()
        var listingInfo: String?

        if isDirectory {
            let listing = scanDirectoryListing(
                in: sourceURL,
                pattern: rule.filenamePattern,
                timeout: Self.fileCoordinationTimeoutSeconds,
                trackAsActive: true
            )
            if listing.cancelled || isRunCancelled() {
                return RuleExecutionResult(wasCancelled: true)
            }
            if listing.timedOut {
                let msg = NSLocalizedString("Timed out accessing folder. Check your SMB or iCloud connection.", comment: "")
                updateRuleError(ruleID: rule.id, message: msg)
                return RuleExecutionResult(errorMessage: msg)
            }
            if let dirError = listing.error, listing.candidates.isEmpty {
                let msg = String(
                    format: NSLocalizedString("Unable to read folder: %@", comment: ""),
                    dirError.localizedDescription
                )
                updateRuleError(ruleID: rule.id, message: msg)
                return RuleExecutionResult(errorMessage: msg)
            }
            matchedURLs = listing.candidates
            candidateDatesByPath = listing.candidateDatesByPath
            if matchedURLs.isEmpty {
                clearRuleError(ruleID: rule.id)
                let trimmed = rule.filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines)
                if listing.totalVisibleItems == 0 {
                    listingInfo = NSLocalizedString("Folder is empty.", comment: "")
                } else if !trimmed.isEmpty {
                    if let sample = listing.sampleFileName {
                        listingInfo = String(
                            format: NSLocalizedString("No files matched \"%@\" (%d item(s) in folder, e.g. %@).", comment: ""),
                            trimmed, listing.totalVisibleItems, sample
                        )
                    } else {
                        listingInfo = String(
                            format: NSLocalizedString("No files matched \"%@\" (%d item(s) in folder).", comment: ""),
                            trimmed, listing.totalVisibleItems
                        )
                    }
                } else {
                    listingInfo = String(
                        format: NSLocalizedString("No supported plug-in files found (%d item(s) in folder).", comment: ""),
                        listing.totalVisibleItems
                    )
                }
                return RuleExecutionResult(infoMessage: listingInfo)
            }
        } else {
            matchedURLs = [sourceURL]
        }

        // Stage all matched candidates into one batch staging folder so we can hash & deduplicate safely
        let batchStagingDir = stagingRootURL.appendingPathComponent("batch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: batchStagingDir) }

        struct RawStagedFile {
            let originalURL: URL
            let stagedURL: URL
            let fileName: String
            let hash: String
            let effectiveDate: Date
        }

        var stagedFiles = [RawStagedFile]()
        var firstReadError: String?

        for (index, url) in matchedURLs.enumerated() {
            if isRunCancelled() {
                return RuleExecutionResult(wasCancelled: true)
            }

            let fileName = url.lastPathComponent
            let normalizedFileName = Self.normalizedLowercaseExtensionFileName(fileName)
            let slotDir = batchStagingDir.appendingPathComponent("\(index)", isDirectory: true)
            let stagedURL = slotDir.appendingPathComponent(normalizedFileName)
            let effectiveDate = candidateDatesByPath[url.path] ?? Self.effectiveCandidateDate(of: url, placeholderURL: nil)

            let copyResult = copyWithCoordinationSync(from: url, to: stagedURL, stagingSlotDir: slotDir)
            if copyResult.cancelled || isRunCancelled() {
                return RuleExecutionResult(wasCancelled: true)
            }
            if let copyErr = copyResult.errorMessage {
                if firstReadError == nil {
                    firstReadError = copyErr
                }
                continue
            }

            guard Self.validatePluginIntegrity(at: stagedURL) else {
                if firstReadError == nil {
                    firstReadError = String(
                        format: NSLocalizedString("Plug-in file appears incomplete or invalid: %@", comment: ""),
                        fileName
                    )
                }
                continue
            }

            guard let hash = Self.sha256Hex(of: stagedURL) else {
                continue
            }

            stagedFiles.append(RawStagedFile(
                originalURL: url,
                stagedURL: stagedURL,
                fileName: fileName,
                hash: hash,
                effectiveDate: effectiveDate
            ))
        }

        guard !stagedFiles.isEmpty else {
            let msg = firstReadError ?? NSLocalizedString("Unable to read matched plug-in files.", comment: "")
            updateRuleError(ruleID: rule.id, message: msg)
            return RuleExecutionResult(errorMessage: msg)
        }

        // Group same-versioned-family builds (e.g. `WCRefine_beta22.deb` & `WCRefine_beta23.deb`) so we only inject
        // the newest version per plugin family, while keeping ALL distinct plugins (e.g. `A.deb`, `B.deb`, `C.dylib`)!
        // `stagedFiles` is already sorted newest-first by effective date then natural filename descending.
        var familyOrder = [String]()
        var groupedByFamily = [String: [RawStagedFile]]()

        for file in stagedFiles {
            let derived = Self.deriveSmartFilenamePattern(from: file.fileName)
            let key = derived.contains("*") ? "family:\(derived.lowercased())" : "exact:\(file.fileName.lowercased())"
            if groupedByFamily[key] == nil {
                familyOrder.append(key)
                groupedByFamily[key] = [file]
            } else {
                groupedByFamily[key]?.append(file)
            }
        }

        var familyWinners = [StagedCandidate]()
        for key in familyOrder {
            guard let group = groupedByFamily[key], !group.isEmpty else { continue }
            let best: RawStagedFile
            if group.count > 1,
               let highestVersion = group.max(by: {
                   $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
               }),
               highestVersion.fileName != group[0].fileName,
               highestVersion.fileName.localizedStandardCompare(group[0].fileName) == .orderedDescending
            {
                best = highestVersion
            } else {
                best = group[0]
            }

            let superseded = group
                .filter { $0.fileName != best.fileName || $0.hash != best.hash }
                .map { ($0.fileName, $0.hash) }

            familyWinners.append(StagedCandidate(
                originalURL: best.originalURL,
                stagedURL: best.stagedURL,
                fileName: best.fileName,
                hash: best.hash,
                effectiveDate: best.effectiveDate,
                familyKey: key,
                supersededSiblings: superseded
            ))
        }

        // Keep newest candidates first so expanded asset deduplication preserves the newest payload.
        familyWinners.sort { lhs, rhs in
            if lhs.effectiveDate != rhs.effectiveDate {
                return lhs.effectiveDate > rhs.effectiveDate
            }
            return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedDescending
        }

        // Resolve target Bundle IDs (explicitly selected on rule, or inferred from .deb Filter plist if empty)
        var targetBundleIDs = rule.targetBundleIDs
        if targetBundleIDs.isEmpty {
            var inferred = [String]()
            for candidate in familyWinners where candidate.stagedURL.pathExtension.lowercased() == "deb" {
                inferred.append(contentsOf: Self.inferInstalledBundleIDsFromDeb(at: candidate.stagedURL))
            }
            targetBundleIDs = uniqueOrdered(inferred)
        }
        if let restrictBid = restrictToBundleID {
            targetBundleIDs = targetBundleIDs.filter { $0 == restrictBid }
            if targetBundleIDs.isEmpty {
                return RuleExecutionResult()
            }
        }
        guard !targetBundleIDs.isEmpty else {
            let msg = NSLocalizedString("No target application specified.", comment: "")
            updateRuleError(ruleID: rule.id, message: msg)
            return RuleExecutionResult(errorMessage: msg)
        }

        // Per-target deduplication + live-asset verification:
        // Adding a new target app or manually removing a plug-in from an app will inject ONLY what is missing!
        var candidatesByBid = [(bid: String, candidates: [StagedCandidate])]()
        for bid in targetBundleIDs {
            if force {
                candidatesByBid.append((bid, familyWinners))
                continue
            }

            let liveAssetNames: Set<String>? = {
                guard let bundleURL = LSApplicationProxy(forIdentifier: bid)?.bundleURL() else {
                    return nil
                }
                return Set(InjectorV3.main.injectedAssetURLsInBundle(bundleURL).map(\.lastPathComponent))
            }()

            let needed = familyWinners.filter {
                !isCandidateUpToDate($0, forBid: bid, rule: rule, liveAssetNames: liveAssetNames)
            }
            if !needed.isEmpty {
                candidatesByBid.append((bid, needed))
            }
        }

        guard !candidatesByBid.isEmpty else {
            clearRuleError(ruleID: rule.id)
            let info: String
            if familyWinners.count == 1 {
                info = String(format: NSLocalizedString("Already up to date: %@", comment: ""), familyWinners[0].fileName)
            } else {
                info = String(format: NSLocalizedString("All %d matched plug-in(s) are already up to date.", comment: ""), familyWinners.count)
            }
            return RuleExecutionResult(infoMessage: info)
        }

        // Perform batch injection per target bundle ID
        return performBatchInjectionSync(
            candidatesByBid: candidatesByBid,
            rule: rule,
            preferredLaunchBundleID: preferredLaunchBundleID
        )
    }

    private func isCandidateUpToDate(
        _ candidate: StagedCandidate,
        forBid bid: String,
        rule: AutoInjectRule,
        liveAssetNames: Set<String>?
    ) -> Bool {
        guard rule.hasInjected(fileName: candidate.fileName, hash: candidate.hash, forBid: bid) else {
            return false
        }
        guard let liveAssetNames, !liveAssetNames.isEmpty else {
            return false
        }
        if let expectedForHash = rule.injectedAssetsByHash[candidate.hash], !expectedForHash.isEmpty {
            return expectedForHash.allSatisfy { liveAssetNames.contains($0) }
        }
        let ext = candidate.stagedURL.pathExtension.lowercased()
        if ext == "dylib" || ext == "framework" || ext == "bundle" {
            return liveAssetNames.contains(candidate.stagedURL.lastPathComponent)
        }
        if let previousAssets = rule.lastInjectedAssetsByBid[bid], !previousAssets.isEmpty {
            return previousAssets.allSatisfy { liveAssetNames.contains($0) }
        }
        return true
    }

    private func performBatchInjectionSync(
        candidatesByBid: [(bid: String, candidates: [StagedCandidate])],
        rule: AutoInjectRule,
        preferredLaunchBundleID: String? = nil
    ) -> RuleExecutionResult {
        DispatchQueue.main.async { self.isInjecting = true }
        defer { DispatchQueue.main.async { self.isInjecting = false } }

        let allUniqueCandidates: [StagedCandidate] = {
            var seen = Set<String>()
            var result = [StagedCandidate]()
            for entry in candidatesByBid {
                for c in entry.candidates where seen.insert(c.hash).inserted {
                    result.append(c)
                }
            }
            return result
        }()

        let initialDisplaySummary: String = allUniqueCandidates.count == 1
            ? allUniqueCandidates[0].fileName
            : String(format: NSLocalizedString("%d plug-in(s)", comment: ""), allUniqueCandidates.count)

        showBanner(
            title: String(format: NSLocalizedString("Injecting %@…", comment: ""), initialDisplaySummary),
            subtitle: rule.displayName,
            isError: false,
            isRunning: true,
            autoDismiss: false
        )

        var outcomes = [AutoInjectTargetOutcome]()
        var succeededTargets = [(bid: String, candidates: [StagedCandidate], injectedAssets: [String], assetsByHash: [String: [String]])]()
        var firstSucceededBid: String?
        var wasCancelled = false

        for entry in candidatesByBid {
            if isRunCancelled() {
                wasCancelled = true
                break
            }

            let bid = entry.bid
            let bidCandidates = entry.candidates
            let displaySummary: String = bidCandidates.count == 1
                ? bidCandidates[0].fileName
                : String(format: NSLocalizedString("%d plug-in(s)", comment: ""), bidCandidates.count)

            let (outcome, record, assetsByHash) = injectBatchIntoSingleTargetSync(
                candidates: bidCandidates,
                displaySummary: displaySummary,
                bid: bid,
                replaceExisting: rule.replaceExisting,
                hostOverride: rule.hostOverride,
                ruleName: rule.displayName
            )
            outcomes.append(outcome)
            if outcome.success {
                succeededTargets.append((bid, bidCandidates, outcome.injectedAssets, assetsByHash))
                if !outcome.injectedAssets.isEmpty, firstSucceededBid == nil || bid == preferredLaunchBundleID {
                    firstSucceededBid = bid
                }
            }
            appendRecord(record)
        }

        let allSucceeded = !wasCancelled && !outcomes.isEmpty && outcomes.allSatisfy(\.success)
        let firstError = outcomes.first(where: { !$0.success })?.message
        let expectedSourcePath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)

        // Merge post-injection metadata into the CURRENT rule on main thread (never overwriting concurrent edits!).
        DispatchQueue.main.sync {
            guard let idx = self.rules.firstIndex(where: { $0.id == rule.id }) else { return }
            guard self.rules[idx].sourcePath.trimmingCharacters(in: .whitespacesAndNewlines) == expectedSourcePath else {
                return
            }

            var lastInjectedNames = [String]()
            for target in succeededTargets {
                let didInjectAnyAsset = !target.injectedAssets.isEmpty
                if didInjectAnyAsset {
                    var mergedAssets = self.rules[idx].lastInjectedAssetsByBid[target.bid] ?? []
                    for asset in target.injectedAssets where !mergedAssets.contains(asset) {
                        mergedAssets.append(asset)
                    }
                    self.rules[idx].lastInjectedAssetsByBid[target.bid] = mergedAssets
                }

                for c in target.candidates {
                    let assetNames = target.assetsByHash[c.hash] ?? []
                    if didInjectAnyAsset {
                        self.rules[idx].recordInjected(
                            fileName: c.fileName,
                            hash: c.hash,
                            forBid: target.bid,
                            assetNames: assetNames
                        )
                        if !lastInjectedNames.contains(c.fileName) {
                            lastInjectedNames.append(c.fileName)
                        }
                    } else {
                        // All assets already existed with `replaceExisting == false`: remember hash without
                        // overwriting lastInjectedFileName/Date.
                        self.rules[idx].recordSuperseded(
                            fileName: c.fileName,
                            hash: c.hash,
                            forBid: target.bid
                        )
                        if !assetNames.isEmpty {
                            self.rules[idx].injectedAssetsByHash[c.hash] = assetNames
                        }
                    }
                    for sibling in c.supersededSiblings {
                        self.rules[idx].recordSuperseded(
                            fileName: sibling.fileName,
                            hash: sibling.hash,
                            forBid: target.bid
                        )
                    }
                }
            }

            if !lastInjectedNames.isEmpty {
                self.rules[idx].lastInjectedFileName = lastInjectedNames.count == 1
                    ? lastInjectedNames[0]
                    : lastInjectedNames.joined(separator: ", ")
                self.rules[idx].lastInjectedDate = Date()
            }

            if allSucceeded {
                self.rules[idx].lastErrorMessage = nil
            } else if let firstError {
                self.rules[idx].lastErrorMessage = firstError
            }
            self.saveRules()
        }

        let uniqueSucceededCandidateCount: Int = {
            var seen = Set<String>()
            for target in succeededTargets where !target.injectedAssets.isEmpty {
                for c in target.candidates {
                    seen.insert(c.hash)
                }
            }
            return seen.count
        }()

        return RuleExecutionResult(
            outcomes: outcomes,
            injectedFileCount: uniqueSucceededCandidateCount,
            errorMessage: allSucceeded ? nil : firstError,
            infoMessage: nil,
            relaunchBid: (allSucceeded && rule.relaunchAfterInject) ? firstSucceededBid : nil,
            wasCancelled: wasCancelled
        )
    }

    private struct ResolvedHostPlan {
        var hostPreferences: [String: InjectorV3.HostPreference] = [:]
        var mainExecutableAssetNames: Set<String> = []
    }

    private func injectBatchIntoSingleTargetSync(
        candidates: [StagedCandidate],
        displaySummary: String,
        bid: String,
        replaceExisting: Bool,
        hostOverride: AutoInjectHostOverride,
        ruleName: String
    ) -> (AutoInjectTargetOutcome, AutoInjectRecord, [String: [String]]) {
        let recordID = UUID()

        guard let proxy = LSApplicationProxy(forIdentifier: bid),
              let bundleURL = proxy.bundleURL()
        else {
            let msg = String(format: NSLocalizedString("Application not found: %@", comment: ""), bid)
            let outcome = AutoInjectTargetOutcome(
                bundleId: bid, appName: bid, fileName: displaySummary,
                success: false, message: msg, injectedAssets: []
            )
            let record = AutoInjectRecord(
                id: recordID, triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                targetBid: bid, targetAppName: bid, success: false, message: msg
            )
            return (outcome, record, [:])
        }

        let appName = proxy.localizedName() ?? bid
        let teamID = proxy.teamID() ?? "0000000000"
        var logFilePath: String?

        do {
            let injector = try InjectorV3(bundleURL)
            defer {
                try? FileManager.default.removeItem(at: injector.temporaryDirectoryURL)
            }

            do {
                if injector.appID.isEmpty { injector.appID = bid }
                if injector.teamID.isEmpty { injector.teamID = teamID }

                let defaults = UserDefaults.standard
                injector.useWeakReference = defaults.object(forKey: "UseWeakReference-\(bid)") as? Bool ?? true
                injector.preferMainExecutable = defaults.object(forKey: "PreferMainExecutable-\(bid)") as? Bool ?? false
                injector.useFrameworkEnumerationFallback = defaults.object(forKey: "UseFrameworkEnumerationFallback-\(bid)") as? Bool ?? true
                if let rawStrategy = defaults.string(forKey: "InjectStrategy-\(bid)"),
                   let strategy = InjectorV3.Strategy(rawValue: rawStrategy)
                {
                    injector.injectStrategy = strategy
                } else {
                    injector.injectStrategy = .lexicographic
                }

                // Expand candidates newest-first, normalize extensions to lowercase, and deduplicate by lastPathComponent.
                var expandedURLs = [URL]()
                var seenAssetNames = Set<String>()
                var assetsByCandidateHash = [String: [String]]()

                for (candidateIndex, candidate) in candidates.enumerated() {
                    let expandedForCandidate = try injector.expandPlugInPackages([candidate.stagedURL])
                    var candidateAssetNames = [String]()
                    for (itemIndex, itemURL) in expandedForCandidate.enumerated() {
                        let normalizedURL = try Self.ensureLowercaseExtensionURL(
                            itemURL,
                            in: injector.temporaryDirectoryURL,
                            slotPrefix: "norm-\(candidateIndex)-\(itemIndex)"
                        )
                        let assetName = normalizedURL.lastPathComponent
                        if !candidateAssetNames.contains(assetName) {
                            candidateAssetNames.append(assetName)
                        }
                        if seenAssetNames.insert(assetName).inserted {
                            expandedURLs.append(normalizedURL)
                        }
                    }
                    assetsByCandidateHash[candidate.hash] = candidateAssetNames
                }

                guard !expandedURLs.isEmpty else {
                    throw InjectorV3.Error.generic(NSLocalizedString("No valid plug-ins found.", comment: ""))
                }

                let liveInjectedURLs = injector.injectedAssetURLsInBundle(bundleURL)
                let persistedURLs = injector.persistedAssetURLs(bid: bid)
                let liveByName = Dictionary(uniqueKeysWithValues: liveInjectedURLs.map { ($0.lastPathComponent, $0) })

                // Respect `replaceExisting == false`: skip any asset already live-installed instead of overwriting.
                if !replaceExisting {
                    expandedURLs.removeAll { liveByName[$0.lastPathComponent] != nil }
                    if expandedURLs.isEmpty {
                        logFilePath = AppUpdateRestoreEngine.persistInjectorLog(from: injector, recordID: recordID)
                        let skipMsg = NSLocalizedString("Skipped: already installed", comment: "")
                        let outcome = AutoInjectTargetOutcome(
                            bundleId: bid, appName: appName, fileName: displaySummary,
                            success: true, message: skipMsg, injectedAssets: []
                        )
                        let record = AutoInjectRecord(
                            id: recordID, triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                            targetBid: bid, targetAppName: appName, success: true,
                            message: skipMsg, logFilePath: logFilePath
                        )
                        return (outcome, record, assetsByCandidateHash)
                    }
                }

                let incomingNames = Set(expandedURLs.map(\.lastPathComponent))
                let oldEnabledToReplace = liveInjectedURLs.filter { incomingNames.contains($0.lastPathComponent) }
                let enabledNameSet = Set(liveInjectedURLs.map(\.lastPathComponent))
                let oldDisabledToDesist = persistedURLs.filter {
                    !enabledNameSet.contains($0.lastPathComponent) && incomingNames.contains($0.lastPathComponent)
                }

                // Resolve host preferences BEFORE ejecting old live plug-ins so live host inspection is accurate.
                let hostPlan = resolveHostPreferences(
                    for: expandedURLs,
                    bundleURL: bundleURL,
                    bid: bid,
                    liveByName: liveByName,
                    hostOverride: hostOverride
                )

                // Capture rollback host plan for `oldEnabledToReplace` before ejecting.
                let rollbackPlan: ResolvedHostPlan = {
                    var plan = ResolvedHostPlan()
                    let storedHosts = InjectorV3.storedHostPreferences(bid: bid)
                    for oldURL in oldEnabledToReplace {
                        let name = oldURL.lastPathComponent
                        if let rep = InjectorV3.replacementInjectionPlan(bundleURL: bundleURL, plugInURL: oldURL) {
                            plan.hostPreferences[name] = rep.preference
                            if rep.forcesMainExecutable {
                                plan.mainExecutableAssetNames.insert(name)
                            }
                        } else if let stored = storedHosts[name] {
                            plan.hostPreferences[name] = stored
                        }
                    }
                    return plan
                }()

                // Atomic replacement:
                // 1. Eject old enabled plug-ins with `shouldDesist: false` so persisted copies are preserved for rollback.
                var didEjectOldEnabled = false
                if replaceExisting, !oldEnabledToReplace.isEmpty {
                    try injector.eject(oldEnabledToReplace, shouldDesist: false)
                    didEjectOldEnabled = true
                }

                // 2. Inject new assets; on failure, roll back `oldEnabledToReplace` from persisted copies.
                do {
                    try injectAssets(expandedURLs, with: hostPlan, shouldPersist: true, using: injector)
                } catch let injectError {
                    if didEjectOldEnabled {
                        let replacedNames = Set(oldEnabledToReplace.map(\.lastPathComponent))
                        let rollbackURLs = injector.persistedAssetURLs(bid: bid).filter {
                            replacedNames.contains($0.lastPathComponent)
                        }
                        if !rollbackURLs.isEmpty {
                            DDLogWarn(
                                "QuickInject failed; rolling back \(rollbackURLs.map(\.lastPathComponent)) for \(bid)",
                                ddlog: injector.logger
                            )
                            do {
                                try injectAssets(rollbackURLs, with: rollbackPlan, shouldPersist: false, using: injector)
                            } catch {
                                DDLogError("QuickInject rollback failed for \(bid): \(error)", ddlog: injector.logger)
                            }
                        }
                    }
                    throw injectError
                }

                // 3. Only after inject succeeds, desist any stale backups that were NOT replaced in place by persist().
                if replaceExisting {
                    let newlyInjectedNames = Set(expandedURLs.map(\.lastPathComponent))
                    let staleBackups = oldDisabledToDesist.filter { !newlyInjectedNames.contains($0.lastPathComponent) }
                    if !staleBackups.isEmpty {
                        injector.desist(staleBackups)
                    }
                }

                logFilePath = AppUpdateRestoreEngine.persistInjectorLog(from: injector, recordID: recordID)

                AppUpdateRestoreEngine.recordActiveSnapshot(bid: bid, bundleURL: bundleURL, appName: appName)
                refreshRestoreStateAsync()

                DispatchQueue.main.async {
                    App.notifyReload(bid: bid)
                }

                let assetNames = expandedURLs.map(\.lastPathComponent)
                let successMessage = injector.didUseMachOEnumerationFallback
                    ? NSLocalizedString("Injected (compatibility mode)", comment: "")
                    : NSLocalizedString("Injected successfully", comment: "")

                let outcome = AutoInjectTargetOutcome(
                    bundleId: bid, appName: appName, fileName: displaySummary,
                    success: true, message: successMessage, injectedAssets: assetNames
                )
                let record = AutoInjectRecord(
                    id: recordID, triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                    targetBid: bid, targetAppName: appName, success: true,
                    message: successMessage, logFilePath: logFilePath
                )
                return (outcome, record, assetsByCandidateHash)
            } catch {
                logFilePath = AppUpdateRestoreEngine.persistInjectorLog(from: injector, recordID: recordID)
                throw error
            }
        } catch {
            DDLogError("QuickInject failed for \(bid): \(error)", ddlog: InjectorV3.main.logger)
            let msg = error.localizedDescription
            let outcome = AutoInjectTargetOutcome(
                bundleId: bid, appName: appName, fileName: displaySummary,
                success: false, message: msg, injectedAssets: []
            )
            let record = AutoInjectRecord(
                id: recordID, triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                targetBid: bid, targetAppName: appName, success: false,
                message: msg, logFilePath: logFilePath
            )
            return (outcome, record, [:])
        }
    }

    /// Injects assets while isolating `forcesMainExecutable` strictly to the plug-in(s) that require it,
    /// without globally mutating `injector.preferMainExecutable` for unrelated plug-ins in a multi-plugin batch.
    private func injectAssets(
        _ assetURLs: [URL],
        with plan: ResolvedHostPlan,
        shouldPersist: Bool,
        using injector: InjectorV3
    ) throws {
        guard !assetURLs.isEmpty else { return }

        let mainForcedAssets = assetURLs.filter { plan.mainExecutableAssetNames.contains($0.lastPathComponent) }
        let regularAssets = assetURLs.filter { !plan.mainExecutableAssetNames.contains($0.lastPathComponent) }

        if mainForcedAssets.isEmpty {
            try injector.inject(assetURLs, shouldPersist: shouldPersist, hostPreferences: plan.hostPreferences)
            return
        }

        let originalPreferMain = injector.preferMainExecutable
        if regularAssets.isEmpty {
            injector.preferMainExecutable = true
            defer { injector.preferMainExecutable = originalPreferMain }
            try injector.inject(assetURLs, shouldPersist: shouldPersist, hostPreferences: plan.hostPreferences)
            return
        }

        // Mixed batch: run main-executable replacements separately so brand-new plug-ins respect app defaults.
        var didFallback = false
        do {
            injector.preferMainExecutable = true
            defer { injector.preferMainExecutable = originalPreferMain }
            let mainPrefs = plan.hostPreferences.filter { plan.mainExecutableAssetNames.contains($0.key) }
            try injector.inject(mainForcedAssets, shouldPersist: shouldPersist, hostPreferences: mainPrefs)
            didFallback = didFallback || injector.didUseMachOEnumerationFallback
        }

        let regularPrefs = plan.hostPreferences.filter { !plan.mainExecutableAssetNames.contains($0.key) }
        try injector.inject(regularAssets, shouldPersist: shouldPersist, hostPreferences: regularPrefs)
        injector.didUseMachOEnumerationFallback = didFallback || injector.didUseMachOEnumerationFallback
    }

    private func resolveHostPreferences(
        for expandedURLs: [URL],
        bundleURL: URL,
        bid: String,
        liveByName: [String: URL],
        hostOverride: AutoInjectHostOverride
    ) -> ResolvedHostPlan {
        var plan = ResolvedHostPlan()
        let selectableURLs = expandedURLs.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "dylib" || ext == "framework"
        }
        guard !selectableURLs.isEmpty else { return plan }

        if let forced = hostOverride.injectorPreference {
            for url in selectableURLs {
                plan.hostPreferences[url.lastPathComponent] = forced
            }
            return plan
        }

        let storedHosts = InjectorV3.storedHostPreferences(bid: bid)
        let smartHosts = InjectorV3.smartHostPreferences(bid: bid)
        let advancedEnabled = InjectorV3.advancedInjectionEnabled(for: bid)
        let availableHosts = InjectorV3.availableDependencyHostNames(in: bundleURL)
        let hasProHost = availableHosts.contains("ProtobufLite3.framework") || availableHosts.contains("ProtobufLite.framework")

        for url in selectableURLs {
            let name = url.lastPathComponent
            // Only preserve replacement host for THIS exact plug-in; never hijack unrelated brand-new plug-ins.
            if let existingLive = liveByName[name],
               let replacement = InjectorV3.replacementInjectionPlan(bundleURL: bundleURL, plugInURL: existingLive)
            {
                if replacement.forcesMainExecutable {
                    plan.mainExecutableAssetNames.insert(name)
                }
                plan.hostPreferences[name] = replacement.preference
                continue
            }
            if let stored = storedHosts[name] {
                plan.hostPreferences[name] = stored
                continue
            }
            if advancedEnabled, let smart = smartHosts[name] {
                plan.hostPreferences[name] = smart
                continue
            }
            if advancedEnabled && hasProHost {
                plan.hostPreferences[name] = .liteFamily
            }
        }
        return plan
    }

    private static func normalizedLowercaseExtensionFileName(_ fileName: String) -> String {
        let url = URL(fileURLWithPath: fileName)
        let ext = url.pathExtension
        guard !ext.isEmpty, ext != ext.lowercased() else {
            return fileName
        }
        return "\(url.deletingPathExtension().lastPathComponent).\(ext.lowercased())"
    }

    private static func ensureLowercaseExtensionURL(
        _ url: URL,
        in temporaryDirectoryURL: URL,
        slotPrefix: String
    ) throws -> URL {
        let originalName = url.lastPathComponent
        let normalizedName = normalizedLowercaseExtensionFileName(originalName)
        guard normalizedName != originalName else {
            return url
        }
        let slotDir = temporaryDirectoryURL.appendingPathComponent(slotPrefix, isDirectory: true)
        try FileManager.default.createDirectory(at: slotDir, withIntermediateDirectories: true)
        let destURL = slotDir.appendingPathComponent(normalizedName)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: url, to: destURL)
        return destURL
    }

    // MARK: - Folder Listing & File Coordination

    private func copyWithCoordinationSync(
        from sourceURL: URL,
        to destURL: URL,
        stagingSlotDir: URL
    ) -> (errorMessage: String?, timedOut: Bool, cancelled: Bool) {
        if isRunCancelled() {
            return (nil, false, true)
        }

        if let values = try? sourceURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == .notDownloaded
        {
            try? FileManager.default.startDownloadingUbiquitousItem(at: sourceURL)
        }

        var didCopy = false
        var copyError: Error?
        var coordError: NSError?

        let coordOutcome = runWithFileCoordinator(
            timeout: Self.fileCoordinationTimeoutSeconds,
            trackAsActive: true
        ) { coordinator in
            coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordError) { coordinatedURL in
                guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { return }
                do {
                    try FileManager.default.createDirectory(at: stagingSlotDir, withIntermediateDirectories: true)
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try? FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: coordinatedURL, to: destURL)
                    didCopy = true
                } catch {
                    try? FileManager.default.removeItem(at: destURL)
                    copyError = error
                }
            }
        }

        if coordOutcome.cancelled || isRunCancelled() {
            try? FileManager.default.removeItem(at: destURL)
            return (nil, false, true)
        }

        if coordOutcome.timedOut {
            try? FileManager.default.removeItem(at: destURL)
            let msg = String(
                format: NSLocalizedString("Timed out reading plug-in file: %@", comment: ""),
                sourceURL.lastPathComponent
            )
            return (msg, true, false)
        }

        if didCopy { return (nil, false, false) }

        // Fallback to direct copy for local root/var paths (never after timeout/cancellation!)
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            do {
                try FileManager.default.createDirectory(at: stagingSlotDir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: destURL.path) {
                    try? FileManager.default.removeItem(at: destURL)
                }
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
                return (nil, false, false)
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                return (error.localizedDescription, false, false)
            }
        }

        let err = copyError?.localizedDescription
            ?? coordError?.localizedDescription
            ?? String(format: NSLocalizedString("Unable to read plug-in file: %@", comment: ""), sourceURL.lastPathComponent)
        return (err, false, false)
    }

    private func coordinatedDirectoryContents(
        at folderURL: URL,
        keys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions = [],
        timeout: TimeInterval = fileCoordinationTimeoutSeconds,
        trackAsActive: Bool = true
    ) -> (urls: [URL], error: Error?, timedOut: Bool, cancelled: Bool) {
        var refreshableFolder = folderURL
        refreshableFolder.removeAllCachedResourceValues()

        var result: [URL]?
        var dirError: Error?
        var coordError: NSError?

        let coordOutcome = runWithFileCoordinator(timeout: timeout, trackAsActive: trackAsActive) { coordinator in
            coordinator.coordinate(readingItemAt: refreshableFolder, options: [], error: &coordError) { coordinatedFolder in
                var mutableCoordinated = coordinatedFolder
                mutableCoordinated.removeAllCachedResourceValues()
                do {
                    result = try FileManager.default.contentsOfDirectory(
                        at: mutableCoordinated,
                        includingPropertiesForKeys: keys,
                        options: options
                    )
                } catch {
                    dirError = error
                }
            }
        }

        if coordOutcome.cancelled {
            return ([], nil, false, true)
        }
        if coordOutcome.timedOut {
            return ([], dirError ?? coordError, true, false)
        }
        if let result {
            return (result, nil, false, false)
        }

        do {
            let direct = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: keys,
                options: options
            )
            return (direct, nil, false, false)
        } catch {
            return ([], dirError ?? coordError ?? error, false, false)
        }
    }

    private func scanDirectoryListing(
        in folderURL: URL,
        pattern: String,
        timeout: TimeInterval = fileCoordinationTimeoutSeconds,
        trackAsActive: Bool = true
    ) -> DirectoryScanListing {
        let (contents, dirError, timedOut, cancelled) = coordinatedDirectoryContents(
            at: folderURL,
            keys: [
                .contentModificationDateKey,
                .creationDateKey,
                .addedToDirectoryDateKey,
                .isDirectoryKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey,
            ],
            options: [],
            timeout: timeout,
            trackAsActive: trackAsActive
        )
        if cancelled {
            return DirectoryScanListing(candidates: [], totalVisibleItems: 0, sampleFileName: nil, error: nil, timedOut: false, cancelled: true)
        }
        if timedOut {
            return DirectoryScanListing(candidates: [], totalVisibleItems: 0, sampleFileName: nil, error: dirError, timedOut: true, cancelled: false)
        }
        guard !contents.isEmpty else {
            return DirectoryScanListing(candidates: [], totalVisibleItems: 0, sampleFileName: nil, error: dirError)
        }

        struct CandidateEntry {
            let url: URL
            let date: Date
        }

        var entriesByName = [String: CandidateEntry]()
        var totalVisibleItems = 0
        var sampleFileName: String?
        var samplePluginFileName: String?

        for url in contents {
            let name = url.lastPathComponent

            if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                guard !realName.isEmpty else { continue }
                totalVisibleItems += 1
                if sampleFileName == nil { sampleFileName = realName }

                let realExt = URL(fileURLWithPath: realName).pathExtension.lowercased()
                if Self.supportedPluginExtensions.contains(realExt) {
                    if samplePluginFileName == nil { samplePluginFileName = realName }
                    if matchesPattern(realName, pattern: pattern) {
                        if trackAsActive {
                            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                        }
                        if entriesByName[realName] == nil {
                            let logicalURL = folderURL.appendingPathComponent(realName)
                            let date = Self.effectiveCandidateDate(of: logicalURL, placeholderURL: url)
                            entriesByName[realName] = CandidateEntry(url: logicalURL, date: date)
                        }
                    }
                }
                continue
            }

            if name.hasPrefix(".") { continue }

            totalVisibleItems += 1
            if sampleFileName == nil { sampleFileName = name }

            let ext = url.pathExtension.lowercased()
            guard Self.supportedPluginExtensions.contains(ext) else { continue }

            // Reject directories masquerading as regular file plug-ins (.dylib/.deb/.zip)
            // and reject regular files masquerading as bundle/framework directories.
            let isDirectory: Bool = {
                if let dir = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory {
                    return dir
                }
                var isDirObjC: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirObjC) && isDirObjC.boolValue
            }()
            if ext == "framework" || ext == "bundle" {
                guard isDirectory else { continue }
            } else {
                guard !isDirectory else { continue }
            }

            if samplePluginFileName == nil { samplePluginFileName = name }

            guard matchesPattern(name, pattern: pattern) else { continue }

            if trackAsActive,
               let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
               values.isUbiquitousItem == true,
               values.ubiquitousItemDownloadingStatus == .notDownloaded
            {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }

            let date = Self.effectiveCandidateDate(of: url, placeholderURL: nil)
            entriesByName[name] = CandidateEntry(url: url, date: date)
        }

        let sortedEntries = entriesByName.values.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedDescending
        }
        let sortedCandidates = sortedEntries.map(\.url)
        let datesByPath = Dictionary(uniqueKeysWithValues: sortedEntries.map { ($0.url.path, $0.date) })

        return DirectoryScanListing(
            candidates: sortedCandidates,
            candidateDatesByPath: datesByPath,
            totalVisibleItems: totalVisibleItems,
            sampleFileName: samplePluginFileName ?? sampleFileName,
            error: dirError
        )
    }

    private static func effectiveCandidateDate(of url: URL, placeholderURL: URL?) -> Date {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .addedToDirectoryDateKey, .creationDateKey]
        let values = (try? url.resourceValues(forKeys: keys))
            ?? placeholderURL.flatMap { try? $0.resourceValues(forKeys: keys) }

        var best: Date?
        if let mtime = values?.contentModificationDate { best = mtime }
        if let added = values?.addedToDirectoryDate { best = best.map { max($0, added) } ?? added }
        if best == nil, let created = values?.creationDate { best = created }
        if best == nil, let posixDate = modificationDate(of: url) { best = posixDate }
        if best == nil, let placeholderURL, let posixDate = modificationDate(of: placeholderURL) { best = posixDate }
        return best ?? .distantPast
    }

    // MARK: - Background Task Protection & Records

    private final class BackgroundTaskToken {
        private let lock = NSLock()
        private var taskID: UIBackgroundTaskIdentifier = .invalid

        func set(_ id: UIBackgroundTaskIdentifier) {
            lock.lock()
            taskID = id
            lock.unlock()
        }

        func end() {
            lock.lock()
            let id = taskID
            taskID = .invalid
            lock.unlock()
            guard id != .invalid else { return }
            let finish = {
                UIApplication.shared.endBackgroundTask(id)
            }
            if Thread.isMainThread {
                finish()
            } else {
                DispatchQueue.main.async(execute: finish)
            }
        }
    }

    private func beginProtectedJob() -> BackgroundTaskToken {
        let token = BackgroundTaskToken()
        let createBlock = {
            let id = UIApplication.shared.beginBackgroundTask(withName: "TrollFoolsQuickInject") {
                token.end()
            }
            token.set(id)
        }
        if Thread.isMainThread {
            createBlock()
        } else {
            DispatchQueue.main.sync(execute: createBlock)
        }
        return token
    }

    private func endProtectedJob(_ token: BackgroundTaskToken) {
        token.end()
    }

    private func appendRecord(_ record: AutoInjectRecord) {
        historyIOQueue.async { [weak self] in
            guard let self else { return }
            let gen = self.nextHistoryGeneration()
            let updated = AppUpdateRestoreEngine.appendHistoryRecordsCrossProcess([record])
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentHistoryGeneration() == gen else { return }
                self.history = updated
            }
        }
    }

    private func updateRuleError(ruleID: UUID, message: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let idx = self.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            self.rules[idx].lastErrorMessage = message
            self.saveRules()
        }
    }

    private func clearRuleError(ruleID: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let idx = self.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            guard self.rules[idx].lastErrorMessage != nil else { return }
            self.rules[idx].lastErrorMessage = nil
            self.saveRules()
        }
    }

    // MARK: - Matching, Hashing & Integrity Helpers

    private func resolveRuleSourceURL(_ rule: AutoInjectRule) -> (url: URL, refreshedBookmark: Data?, usedBookmark: Bool)? {
        if let bookmarkData = rule.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                var refreshed: Data?
                if isStale {
                    let accessing = resolved.startAccessingSecurityScopedResource()
                    refreshed = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                    if accessing {
                        resolved.stopAccessingSecurityScopedResource()
                    }
                }
                return (resolved, refreshed, true)
            }
        }

        let trimmedPath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }
        return (URL(fileURLWithPath: trimmedPath), nil, false)
    }

    /// Flexible matcher:
    /// - Empty pattern matches all supported plug-ins in folder.
    /// - Comma/semicolon/newline separated tokens.
    /// - Tokens with `*` or `?` match as glob wildcards (case-insensitive, NFC-normalized).
    /// - Plain keyword tokens (e.g. `WCRefine`) match any filename containing that keyword (case-insensitive, NFC-normalized).
    func matchesPattern(_ filename: String, pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let normalizedName = filename.precomposedStringWithCanonicalMapping
        let tokens = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ",;，；\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }

        for token in tokens {
            if token.contains("*") || token.contains("?") {
                let escaped = NSRegularExpression.escapedPattern(for: token)
                    .replacingOccurrences(of: "\\*", with: ".*")
                    .replacingOccurrences(of: "\\?", with: ".")
                if let regex = try? NSRegularExpression(pattern: "^\(escaped)$", options: [.caseInsensitive]),
                   regex.firstMatch(in: normalizedName, range: NSRange(normalizedName.startIndex..., in: normalizedName)) != nil
                {
                    return true
                }
            } else {
                if normalizedName.localizedCaseInsensitiveContains(token) {
                    return true
                }
            }
        }
        return false
    }

    static func deriveSmartFilenamePattern(from fileName: String) -> String {
        let normalized = fileName.precomposedStringWithCanonicalMapping
        let url = URL(fileURLWithPath: normalized)
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        guard !ext.isEmpty, !stem.isEmpty else { return normalized }

        let pattern = #"([_\-\s])((?:(?:[vVrRbB]|alpha|beta|rc|pre|dev|debug|release|build|nightly|snapshot)[._\-]?)?\d+[a-zA-Z0-9]*(?:[.\-+](?:\d+[a-zA-Z0-9]*|(?:alpha|beta|rc|pre|dev|debug|release|build|nightly|snapshot)[._\-]?[0-9a-zA-Z]*))*)(?=[_\-\s]|$)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let fullRange = Range(match.range, in: stem),
           let sepRange = Range(match.range(at: 1), in: stem)
        {
            let prefix = String(stem[..<fullRange.lowerBound])
            if prefix.count >= 2 {
                let separator = String(stem[sepRange])
                let suffix = String(stem[fullRange.upperBound...])
                return "\(prefix)\(separator)*\(suffix).\(ext)"
            }
        }
        return normalized
    }

    private func uniqueOrdered(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for item in items where seen.insert(item).inserted {
            result.append(item)
        }
        return result
    }

    private static func fileStat(of url: URL) -> (size: Int64, mtime: TimeInterval, isDirectory: Bool)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let fileType = attrs[.type] as? FileAttributeType
        let isDirectory = (fileType == .typeDirectory)
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

        if !isDirectory {
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            return (size, mtime, false)
        }

        var totalSize: Int64 = 0
        var latestMtime = mtime
        if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        ) {
            while let child = enumerator.nextObject() as? URL {
                guard let vals = try? child.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      vals.isRegularFile == true
                else { continue }
                totalSize += Int64(vals.fileSize ?? 0)
                if let childDate = vals.contentModificationDate?.timeIntervalSince1970, childDate > latestMtime {
                    latestMtime = childDate
                }
            }
        }
        return (totalSize, latestMtime, true)
    }

    private static func modificationDate(of url: URL) -> Date? {
        guard let stat = fileStat(of: url) else { return nil }
        return Date(timeIntervalSince1970: stat.mtime)
    }

    private static func validatePluginIntegrity(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return false
        }
        let ext = url.pathExtension.lowercased()
        if ext == "framework" || ext == "bundle" {
            return isDir.boolValue
        }
        guard !isDir.boolValue else {
            return false
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8), header.count >= 4 else { return false }

        switch ext {
        case "deb":
            return header.count >= 8 && header == Data("!<arch>\n".utf8)
        case "zip":
            return header[0] == 0x50 && header[1] == 0x4B
        case "dylib":
            let magic = UInt32(header[0])
                | (UInt32(header[1]) << 8)
                | (UInt32(header[2]) << 16)
                | (UInt32(header[3]) << 24)
            let validMagics: Set<UInt32> = [
                0xFEED_FACE, 0xCEFA_EDFE,
                0xFEED_FACF, 0xCFFA_EDFE,
                0xCAFE_BABE, 0xBEBA_FECA,
                0xCAFE_BABF, 0xBFBA_FECA,
            ]
            return validMagics.contains(magic)
        default:
            return true
        }
    }

    private static func sha256Hex(of url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }

        var hasher = SHA256()
        do {
            if !isDir.boolValue {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                    hasher.update(data: chunk)
                }
            } else {
                guard let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey]
                ) else { return nil }
                var files = [URL]()
                while let item = enumerator.nextObject() as? URL {
                    if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                        files.append(item)
                    }
                }
                files.sort { $0.path < $1.path }
                let basePath = url.path
                for file in files {
                    let rel = String(file.path.dropFirst(basePath.count))
                    hasher.update(data: Data(rel.utf8))
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    while let chunk = try handle.read(upToCount: 65536), !chunk.isEmpty {
                        hasher.update(data: chunk)
                    }
                }
            }
        } catch {
            return nil
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func inferInstalledBundleIDsFromDeb(at debURL: URL) -> [String] {
        guard let archiveData = try? Data(contentsOf: debURL),
              let reader = try? ArArchiveReader(archive: [UInt8](archiveData))
        else { return [] }

        var tarData: Data?
        for (header, bytes) in reader {
            let payload = Data(bytes)
            switch header.name {
            case "data.tar": tarData = payload
            case "data.tar.gz": tarData = try? GzipArchive.unarchive(archive: payload)
            case "data.tar.bz2": tarData = try? BZip2.decompress(data: payload)
            case "data.tar.lzma": tarData = try? LZMA.decompress(data: payload)
            case "data.tar.xz": tarData = try? XZArchive.unarchive(archive: payload)
            case "data.tar.lz4": tarData = try? LZ4.decompress(data: payload)
            case "data.tar.zst": tarData = TFZStdDecompressData(payload)
            default: continue
            }
            if tarData != nil { break }
        }

        guard let tarData else { return [] }
        let tempTar = InjectorV3.temporaryRoot.appendingPathComponent("filter-\(UUID().uuidString).tar")
        defer { try? FileManager.default.removeItem(at: tempTar) }
        guard (try? tarData.write(to: tempTar)) != nil,
              let handle = try? FileHandle(forReadingFrom: tempTar)
        else { return [] }
        defer { try? handle.close() }

        var inferred = [String]()
        var seen = Set<String>()
        var tarReader = TarReader(fileHandle: handle)
        while let entry = try? tarReader.read() {
            guard entry.info.type == .regular,
                  entry.info.name.lowercased().hasSuffix(".plist"),
                  entry.info.name.contains("DynamicLibraries"),
                  let data = entry.data,
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let filter = plist["Filter"] as? [String: Any],
                  let bundles = filter["Bundles"] as? [String]
            else { continue }
            for bid in bundles where seen.insert(bid).inserted {
                if LSApplicationProxy(forIdentifier: bid)?.bundleURL() != nil {
                    inferred.append(bid)
                }
            }
        }
        return inferred
    }
}
