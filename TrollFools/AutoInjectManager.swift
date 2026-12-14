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
        let matchedFiles: [String]
        let newFilesCount: Int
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
    private static let maxHistoryCount = 60

    private let workQueue = DispatchQueue(label: "wiki.qaq.TrollFools.quickInject.work", qos: .userInitiated)
    private var bannerDismissWorkItem: DispatchWorkItem?
    private var launchCountdownTimer: DispatchSourceTimer?
    private let executionLock = NSLock()
    private var isBusyRunning: Bool = false

    private lazy var storageDirectoryURL: URL = {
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
        // Ensure any legacy background daemon from older builds is cleanly stopped when switched to manual Quick Inject.
        if !settings.backgroundDaemonEnabled {
            workQueue.async {
                _ = AppUpdateDaemonController.stopDaemon()
            }
        }
    }

    // MARK: - Persistence

    private func ensureWritableDirectory(_ url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return FileManager.default.isWritableFile(atPath: url.path)
        } catch {
            return false
        }
    }

    private func loadPersistedState() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: rulesFileURL),
           let decoded = try? decoder.decode([AutoInjectRule].self, from: data)
        {
            rules = decoded
            migrateRulesIfNeeded()
        }

        if let data = try? Data(contentsOf: settingsFileURL),
           let decoded = try? decoder.decode(AutoInjectSettings.self, from: data)
        {
            settings = decoded
        }
        // Force-disable legacy automatic triggers so nothing ever runs behind the user's back.
        settings.autoScanOnForeground = false
        settings.foregroundPollingEnabled = false
        settings.httpServerEnabled = false
        settings.autoRememberOnInject = false

        reloadHistoryFromDiskSync()
    }

    private func reloadHistoryFromDiskSync() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let loaded: [AutoInjectRecord]? = AppUpdateRestoreEngine.withFileLock(at: AppUpdateRestoreEngine.historyLockFileURL) {
            guard let data = try? Data(contentsOf: historyFileURL) else { return nil }
            return try? decoder.decode([AutoInjectRecord].self, from: data)
        } ?? nil
        if let loaded {
            if Thread.isMainThread {
                history = loaded
            } else {
                DispatchQueue.main.async { [weak self] in
                    self?.history = loaded
                }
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

    private func saveHistory() {
        let snapshot = history
        _ = AppUpdateRestoreEngine.withFileLock(at: AppUpdateRestoreEngine.historyLockFileURL) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: historyFileURL, options: .atomic)
        }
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
        let folderName = folderURL.lastPathComponent

        if let idx = rules.firstIndex(where: {
            $0.targetBundleIDs == [targetBid] &&
                $0.sourceKind == .folder &&
                URL(fileURLWithPath: $0.sourcePath).standardizedFileURL.path == path &&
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
        history.removeAll()
        saveHistory()
    }

    func rules(targeting bid: String) -> [AutoInjectRule] {
        rules.filter { $0.targetBundleIDs.contains(bid) }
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
                    self.openApplication(bundleID: target.bundleID)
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

    // MARK: - Manual Check & Batch Inject (ONLY triggered by user tap)

    private func tryAcquireExecutionSlot() -> Bool {
        executionLock.lock()
        defer { executionLock.unlock() }
        if isBusyRunning {
            return false
        }
        isBusyRunning = true
        return true
    }

    private func releaseExecutionSlot() {
        executionLock.lock()
        isBusyRunning = false
        executionLock.unlock()
    }

    func manualCheckAndInjectAll(
        ruleIDs: [UUID]? = nil,
        force: Bool = false,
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
            completion?(AutoInjectBatchResponse(ok: true, message: msg, results: []))
            return
        }

        guard tryAcquireExecutionSlot() else {
            return
        }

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

            for ruleID in targetIDs {
                let res = self.executeRuleCheckAndInjectSync(ruleID: ruleID, force: force)
                allOutcomes.append(contentsOf: res.outcomes)
                injectedFilesTotal += res.injectedFileCount
                if firstError == nil, let err = res.errorMessage {
                    firstError = err
                }
                if firstInfo == nil, let info = res.infoMessage {
                    firstInfo = info
                }
                if bidToRelaunchAtEnd == nil, let launchBid = res.relaunchBid {
                    bidToRelaunchAtEnd = launchBid
                }
            }

            let allSucceeded = allOutcomes.allSatisfy(\.success) && (firstError == nil || !allOutcomes.isEmpty)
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
                let uniqueApps = self.uniqueOrdered(allOutcomes.map(\.appName))
                let title = injectedFilesTotal == 1
                    ? String(format: NSLocalizedString("Injected %@", comment: ""), allOutcomes.first?.fileName ?? "")
                    : String(format: NSLocalizedString("Injected %d plug-in(s)", comment: ""), injectedFilesTotal)
                let subtitle = String(format: NSLocalizedString("Target: %@", comment: ""), uniqueApps.joined(separator: ", "))
                summaryMessage = "\(title) (\(subtitle))"

                let launchOutcome = bidToRelaunchAtEnd.flatMap { bid in
                    allOutcomes.first(where: { $0.success && $0.bundleId == bid })
                } ?? allOutcomes.first(where: \.success)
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
            } else {
                let failed = allOutcomes.first(where: { !$0.success })
                let okCount = allOutcomes.filter(\.success).count
                let failCount = allOutcomes.count - okCount
                summaryMessage = failed?.message ?? String(
                    format: NSLocalizedString("Processed %d target(s): %d succeeded, %d failed.", comment: ""),
                    allOutcomes.count, okCount, failCount
                )
                self.showBanner(
                    title: NSLocalizedString("Quick Inject Failed", comment: ""),
                    subtitle: summaryMessage,
                    isError: true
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
        completion: ((AutoInjectBatchResponse) -> Void)? = nil
    ) {
        manualCheckAndInjectAll(ruleIDs: [id], force: force, completion: completion)
    }

    // MARK: - Single Rule Execution (Supports 1 or Multiple New Matching Files)

    private struct RuleExecutionResult {
        var outcomes: [AutoInjectTargetOutcome] = []
        var injectedFileCount: Int = 0
        var errorMessage: String? = nil
        var infoMessage: String? = nil
        var relaunchBid: String? = nil
    }

    private struct StagedCandidate {
        let originalURL: URL
        let stagedURL: URL
        let fileName: String
        let hash: String
        let familyKey: String?
        let supersededSiblings: [(fileName: String, hash: String)]
    }

    private struct DirectoryScanListing {
        var candidates: [URL]
        var totalVisibleItems: Int
        var sampleFileName: String?
        var error: Error?
    }

    private func executeRuleCheckAndInjectSync(ruleID: UUID, force: Bool) -> RuleExecutionResult {
        guard let rule: AutoInjectRule = DispatchQueue.main.sync(execute: {
            self.rules.first(where: { $0.id == ruleID })
        }) else {
            return RuleExecutionResult(errorMessage: NSLocalizedString("Rule not found.", comment: ""))
        }

        guard let resolved = resolveRuleSourceURL(rule) else {
            let msg = NSLocalizedString("No folder or file path configured.", comment: "")
            updateRuleError(ruleID: rule.id, message: msg)
            return RuleExecutionResult(errorMessage: msg)
        }

        if let refreshedBookmark = resolved.refreshedBookmark {
            DispatchQueue.main.async { [weak self] in
                guard let self, let idx = self.rules.firstIndex(where: { $0.id == rule.id }) else { return }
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
        var listingInfo: String?

        if isDirectory {
            let listing = scanDirectoryListing(in: sourceURL, pattern: rule.filenamePattern)
            if let dirError = listing.error, listing.candidates.isEmpty {
                let msg = String(
                    format: NSLocalizedString("Unable to read folder: %@", comment: ""),
                    dirError.localizedDescription
                )
                updateRuleError(ruleID: rule.id, message: msg)
                return RuleExecutionResult(errorMessage: msg)
            }
            matchedURLs = listing.candidates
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
        }

        var stagedFiles = [RawStagedFile]()
        var firstReadError: String?

        for (index, url) in matchedURLs.enumerated() {
            let fileName = url.lastPathComponent
            let slotDir = batchStagingDir.appendingPathComponent("\(index)", isDirectory: true)
            let stagedURL = slotDir.appendingPathComponent(fileName)

            let copyErr = copyWithCoordinationSync(from: url, to: stagedURL, stagingSlotDir: slotDir)
            if let copyErr {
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
                hash: hash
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

        var toInject = [StagedCandidate]()
        for key in familyOrder {
            guard let group = groupedByFamily[key], !group.isEmpty else { continue }
            // Pick best candidate in this version family:
            // If multiple versions exist, compare versioned filename naturally when dates are close, otherwise newest date first (group[0]).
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

            if !force && rule.hasInjected(fileName: best.fileName, hash: best.hash) {
                continue
            }

            let superseded = group
                .filter { $0.fileName != best.fileName || $0.hash != best.hash }
                .map { ($0.fileName, $0.hash) }

            toInject.append(StagedCandidate(
                originalURL: best.originalURL,
                stagedURL: best.stagedURL,
                fileName: best.fileName,
                hash: best.hash,
                familyKey: key,
                supersededSiblings: superseded
            ))
        }

        guard !toInject.isEmpty else {
            clearRuleError(ruleID: rule.id)
            let info: String
            if stagedFiles.count == 1 {
                info = String(format: NSLocalizedString("Already up to date: %@", comment: ""), stagedFiles[0].fileName)
            } else {
                info = String(format: NSLocalizedString("All %d matched plug-in(s) are already up to date.", comment: ""), stagedFiles.count)
            }
            return RuleExecutionResult(infoMessage: info)
        }

        // Resolve target Bundle IDs (explicitly selected on rule, or inferred from .deb Filter plist if empty)
        var targetBundleIDs = rule.targetBundleIDs
        if targetBundleIDs.isEmpty {
            var inferred = [String]()
            for candidate in toInject where candidate.stagedURL.pathExtension.lowercased() == "deb" {
                inferred.append(contentsOf: Self.inferInstalledBundleIDsFromDeb(at: candidate.stagedURL))
            }
            targetBundleIDs = uniqueOrdered(inferred)
        }
        guard !targetBundleIDs.isEmpty else {
            let msg = NSLocalizedString("No target application specified.", comment: "")
            updateRuleError(ruleID: rule.id, message: msg)
            return RuleExecutionResult(errorMessage: msg)
        }

        // Perform ONE clean batch injection (1 file -> 1 file; N files -> all N files in one shot!)
        let batchResult = performBatchInjectionSync(
            candidates: toInject,
            targetBundleIDs: targetBundleIDs,
            rule: rule
        )

        return batchResult
    }

    private func performBatchInjectionSync(
        candidates: [StagedCandidate],
        targetBundleIDs: [String],
        rule: AutoInjectRule
    ) -> RuleExecutionResult {
        DispatchQueue.main.async { self.isInjecting = true }
        defer { DispatchQueue.main.async { self.isInjecting = false } }

        let displaySummary: String = candidates.count == 1
            ? candidates[0].fileName
            : String(format: NSLocalizedString("%d plug-in(s)", comment: ""), candidates.count)

        showBanner(
            title: String(format: NSLocalizedString("Injecting %@…", comment: ""), displaySummary),
            subtitle: rule.displayName,
            isError: false,
            isRunning: true,
            autoDismiss: false
        )

        let stagedURLs = candidates.map(\.stagedURL)
        var outcomes = [AutoInjectTargetOutcome]()
        var updatedAssetsByBid = rule.lastInjectedAssetsByBid
        var firstSucceededBid: String?

        for bid in targetBundleIDs {
            let (outcome, record) = injectBatchIntoSingleTargetSync(
                stagedURLs: stagedURLs,
                displaySummary: displaySummary,
                bid: bid,
                previousRuleAssetNames: updatedAssetsByBid[bid] ?? [],
                replaceExisting: rule.replaceExisting,
                hostOverride: rule.hostOverride,
                ruleName: rule.displayName
            )
            outcomes.append(outcome)
            if outcome.success {
                var mergedAssets = updatedAssetsByBid[bid] ?? []
                for asset in outcome.injectedAssets where !mergedAssets.contains(asset) {
                    mergedAssets.append(asset)
                }
                updatedAssetsByBid[bid] = mergedAssets
                if firstSucceededBid == nil {
                    firstSucceededBid = bid
                }
            }
            appendRecord(record)
        }

        let allSucceeded = !outcomes.isEmpty && outcomes.allSatisfy(\.success)
        let firstError = outcomes.first(where: { !$0.success })?.message

        DispatchQueue.main.sync {
            guard let idx = self.rules.firstIndex(where: { $0.id == rule.id }) else { return }
            self.rules[idx].lastInjectedAssetsByBid = updatedAssetsByBid
            if allSucceeded {
                for c in candidates {
                    self.rules[idx].recordInjected(fileName: c.fileName, hash: c.hash)
                    for sibling in c.supersededSiblings {
                        self.rules[idx].recordInjected(fileName: sibling.fileName, hash: sibling.hash)
                    }
                }
                // Show clean display of last injected summary
                self.rules[idx].lastInjectedFileName = candidates.count == 1
                    ? candidates[0].fileName
                    : candidates.map(\.fileName).joined(separator: ", ")
                self.rules[idx].lastInjectedDate = Date()
                self.rules[idx].lastErrorMessage = nil
            } else {
                self.rules[idx].lastErrorMessage = firstError
            }
            self.saveRules()
        }

        return RuleExecutionResult(
            outcomes: outcomes,
            injectedFileCount: allSucceeded ? candidates.count : 0,
            errorMessage: allSucceeded ? nil : firstError,
            infoMessage: nil,
            relaunchBid: (allSucceeded && rule.relaunchAfterInject) ? firstSucceededBid : nil
        )
    }

    private func injectBatchIntoSingleTargetSync(
        stagedURLs: [URL],
        displaySummary: String,
        bid: String,
        previousRuleAssetNames: [String],
        replaceExisting: Bool,
        hostOverride: AutoInjectHostOverride,
        ruleName: String
    ) -> (AutoInjectTargetOutcome, AutoInjectRecord) {
        guard let proxy = LSApplicationProxy(forIdentifier: bid),
              let bundleURL = proxy.bundleURL()
        else {
            let msg = String(format: NSLocalizedString("Application not found: %@", comment: ""), bid)
            let outcome = AutoInjectTargetOutcome(
                bundleId: bid, appName: bid, fileName: displaySummary,
                success: false, message: msg, injectedAssets: []
            )
            let record = AutoInjectRecord(
                triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                targetBid: bid, targetAppName: bid, success: false, message: msg
            )
            return (outcome, record)
        }

        let appName = proxy.localizedName() ?? bid
        let teamID = proxy.teamID() ?? "0000000000"
        var logFilePath: String?

        do {
            let injector = try InjectorV3(bundleURL)
            logFilePath = injector.latestLogFileURL?.path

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

            // Expand ALL matched packages in this batch together (1 or multiple debs/dylibs)
            let expandedURLs = try injector.expandPlugInPackages(stagedURLs)
            let incomingNames = Set(expandedURLs.map(\.lastPathComponent))
            let candidateOldNames = incomingNames

            let liveInjectedURLs = injector.injectedAssetURLsInBundle(bundleURL)
            let persistedURLs = injector.persistedAssetURLs(bid: bid)
            let liveByName = Dictionary(uniqueKeysWithValues: liveInjectedURLs.map { ($0.lastPathComponent, $0) })

            let oldEnabledToReplace = liveInjectedURLs.filter { candidateOldNames.contains($0.lastPathComponent) }
            let enabledNameSet = Set(liveInjectedURLs.map(\.lastPathComponent))
            let oldDisabledToDesist = persistedURLs.filter {
                !enabledNameSet.contains($0.lastPathComponent) && candidateOldNames.contains($0.lastPathComponent)
            }

            let hostPreferences = resolveHostPreferences(
                for: expandedURLs,
                bundleURL: bundleURL,
                bid: bid,
                liveByName: liveByName,
                oldEnabledToReplace: oldEnabledToReplace,
                hostOverride: hostOverride,
                injector: injector
            )

            if replaceExisting {
                if !oldEnabledToReplace.isEmpty {
                    try injector.eject(oldEnabledToReplace, shouldDesist: true)
                }
                if !oldDisabledToDesist.isEmpty {
                    injector.desist(oldDisabledToDesist)
                }
            }

            try injector.inject(expandedURLs, shouldPersist: true, hostPreferences: hostPreferences)
            logFilePath = injector.latestLogFileURL?.path ?? logFilePath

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
                triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                targetBid: bid, targetAppName: appName, success: true,
                message: successMessage, logFilePath: logFilePath
            )
            return (outcome, record)
        } catch {
            DDLogError("QuickInject failed for \(bid): \(error)", ddlog: InjectorV3.main.logger)
            let msg = error.localizedDescription
            let outcome = AutoInjectTargetOutcome(
                bundleId: bid, appName: appName, fileName: displaySummary,
                success: false, message: msg, injectedAssets: []
            )
            let record = AutoInjectRecord(
                triggerSource: .manualScan, ruleName: ruleName, fileName: displaySummary,
                targetBid: bid, targetAppName: appName, success: false,
                message: msg, logFilePath: logFilePath
            )
            return (outcome, record)
        }
    }

    private func resolveHostPreferences(
        for expandedURLs: [URL],
        bundleURL: URL,
        bid: String,
        liveByName: [String: URL],
        oldEnabledToReplace: [URL],
        hostOverride: AutoInjectHostOverride,
        injector: InjectorV3
    ) -> [String: InjectorV3.HostPreference] {
        var result = [String: InjectorV3.HostPreference]()
        let selectableURLs = expandedURLs.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "dylib" || ext == "framework"
        }
        guard !selectableURLs.isEmpty else { return result }

        if let forced = hostOverride.injectorPreference {
            for url in selectableURLs {
                result[url.lastPathComponent] = forced
            }
            return result
        }

        let storedHosts = InjectorV3.storedHostPreferences(bid: bid)
        let smartHosts = InjectorV3.smartHostPreferences(bid: bid)
        let advancedEnabled = InjectorV3.advancedInjectionEnabled(for: bid)
        let availableHosts = InjectorV3.availableDependencyHostNames(in: bundleURL)
        let hasProHost = availableHosts.contains("ProtobufLite3.framework") || availableHosts.contains("ProtobufLite.framework")

        let fallbackReplacementPlan: PlugInReplacementPlan? = oldEnabledToReplace.compactMap {
            InjectorV3.replacementInjectionPlan(bundleURL: bundleURL, plugInURL: $0)
        }.first

        for url in selectableURLs {
            let name = url.lastPathComponent
            if let existingLive = liveByName[name],
               let plan = InjectorV3.replacementInjectionPlan(bundleURL: bundleURL, plugInURL: existingLive)
            {
                if plan.forcesMainExecutable { injector.preferMainExecutable = true }
                result[name] = plan.preference
                continue
            }
            if let plan = fallbackReplacementPlan {
                if plan.forcesMainExecutable { injector.preferMainExecutable = true }
                result[name] = plan.preference
                continue
            }
            if let stored = storedHosts[name] {
                result[name] = stored
                continue
            }
            if advancedEnabled, let smart = smartHosts[name] {
                result[name] = smart
                continue
            }
            if advancedEnabled && hasProHost {
                result[name] = .liteFamily
            }
        }
        return result
    }

    // MARK: - Folder Listing & File Coordination

    private func copyWithCoordinationSync(from sourceURL: URL, to destURL: URL, stagingSlotDir: URL) -> String? {
        if let values = try? sourceURL.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus == .notDownloaded
        {
            try? FileManager.default.startDownloadingUbiquitousItem(at: sourceURL)
        }

        var didCopy = false
        var copyError: Error?
        var coordError: NSError?

        NSFileCoordinator().coordinate(readingItemAt: sourceURL, options: [], error: &coordError) { coordinatedURL in
            guard FileManager.default.fileExists(atPath: coordinatedURL.path) else { return }
            do {
                try FileManager.default.createDirectory(at: stagingSlotDir, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: coordinatedURL, to: destURL)
                didCopy = true
            } catch {
                copyError = error
            }
        }

        if didCopy { return nil }

        // Fallback to direct copy for local root/var paths
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            do {
                try FileManager.default.createDirectory(at: stagingSlotDir, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
                return nil
            } catch {
                return error.localizedDescription
            }
        }

        return copyError?.localizedDescription
            ?? coordError?.localizedDescription
            ?? String(format: NSLocalizedString("Unable to read plug-in file: %@", comment: ""), sourceURL.lastPathComponent)
    }

    private func coordinatedDirectoryContents(
        at folderURL: URL,
        keys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions = []
    ) -> (urls: [URL], error: Error?) {
        var refreshableFolder = folderURL
        refreshableFolder.removeAllCachedResourceValues()

        var result: [URL]?
        var dirError: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: refreshableFolder, options: [], error: &coordError) { coordinatedFolder in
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
        if let result {
            return (result, nil)
        }
        do {
            let direct = try FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: keys,
                options: options
            )
            return (direct, nil)
        } catch {
            return ([], dirError ?? coordError ?? error)
        }
    }

    private func scanDirectoryListing(in folderURL: URL, pattern: String) -> DirectoryScanListing {
        let (contents, dirError) = coordinatedDirectoryContents(
            at: folderURL,
            keys: [
                .contentModificationDateKey,
                .creationDateKey,
                .addedToDirectoryDateKey,
                .isDirectoryKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey,
            ],
            options: []
        )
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
                        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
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
            if samplePluginFileName == nil { samplePluginFileName = name }

            guard matchesPattern(name, pattern: pattern) else { continue }

            if let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
               values.isUbiquitousItem == true,
               values.ubiquitousItemDownloadingStatus == .notDownloaded
            {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }

            let date = Self.effectiveCandidateDate(of: url, placeholderURL: nil)
            entriesByName[name] = CandidateEntry(url: url, date: date)
        }

        let sortedCandidates = entriesByName.values.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date > rhs.date
            }
            return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedDescending
        }.map(\.url)

        return DirectoryScanListing(
            candidates: sortedCandidates,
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

    private func beginProtectedJob() -> UIBackgroundTaskIdentifier {
        var taskID: UIBackgroundTaskIdentifier = .invalid
        let createBlock = {
            taskID = UIApplication.shared.beginBackgroundTask(withName: "TrollFoolsQuickInject") {
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                    taskID = .invalid
                }
            }
        }
        if Thread.isMainThread {
            createBlock()
        } else {
            DispatchQueue.main.sync(execute: createBlock)
        }
        return taskID
    }

    private func endProtectedJob(_ taskID: UIBackgroundTaskIdentifier) {
        DispatchQueue.main.async {
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
            }
        }
    }

    private func appendRecord(_ record: AutoInjectRecord) {
        AppUpdateRestoreEngine.appendHistoryRecordsCrossProcess([record])
        reloadHistoryFromDiskSync()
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

    private func resolveRuleSourceURL(_ rule: AutoInjectRule) -> (url: URL, refreshedBookmark: Data?)? {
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
                return (resolved, refreshed)
            }
        }

        let trimmedPath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }
        return (URL(fileURLWithPath: trimmedPath), nil)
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

        let pattern = #"([_\-\s])([vV]?\d+[a-zA-Z0-9]*(?:[.\-+](?:\d+[a-zA-Z0-9]*|(?:alpha|beta|rc|pre|dev|debug|release|nightly|snapshot)[0-9a-zA-Z]*))*)(?=[_\-\s]|$)"#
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
        let ext = url.pathExtension.lowercased()
        if ext == "framework" || ext == "bundle" {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 8)
        guard header.count >= 4 else { return false }

        switch ext {
        case "deb":
            return header.count >= 8 && header == Data("!<arch>\n".utf8)
        case "zip":
            return header[0] == 0x50 && header[1] == 0x4B
        case "dylib":
            let magic = header.withUnsafeBytes { $0.load(as: UInt32.self) }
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
        if !isDir.boolValue {
            guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            while true {
                let chunk = handle.readData(ofLength: 65536)
                if chunk.isEmpty { break }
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
                if let handle = try? FileHandle(forReadingFrom: file) {
                    while true {
                        let chunk = handle.readData(ofLength: 65536)
                        if chunk.isEmpty { break }
                        hasher.update(data: chunk)
                    }
                    try? handle.close()
                }
            }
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
