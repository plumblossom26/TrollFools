//
//  AutoInjectModels.swift
//  TrollFools
//
//  Created by AutoInject on 2026/12/12.
//

import Foundation

enum AutoInjectSourceKind: String, Codable, CaseIterable, Identifiable {
    case folder
    case file
    case pushOnly

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .folder:
            return NSLocalizedString("Shared Folder", comment: "")
        case .file:
            return NSLocalizedString("Single File", comment: "")
        case .pushOnly:
            return NSLocalizedString("PC Push Preset", comment: "")
        }
    }

    var systemImage: String {
        switch self {
        case .folder:
            return "folder"
        case .file:
            return "doc"
        case .pushOnly:
            return "antenna.radiowaves.left.and.right"
        }
    }
}

enum AutoInjectHostOverride: Equatable, Hashable, Codable {
    case followAppSettings
    case standard
    case liteFamily
    case named(String)

    private static let followValue = "follow"
    private static let standardValue = "standard"
    private static let liteValue = "lite"
    private static let namedPrefix = "named:"

    var storageValue: String {
        switch self {
        case .followAppSettings:
            return Self.followValue
        case .standard:
            return Self.standardValue
        case .liteFamily:
            return Self.liteValue
        case let .named(name):
            return Self.namedPrefix + name
        }
    }

    init(storageValue: String) {
        let trimmed = storageValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == Self.followValue || trimmed.lowercased() == "auto" {
            self = .followAppSettings
        } else if trimmed == Self.standardValue || trimmed.lowercased() == "default" {
            self = .standard
        } else if trimmed.lowercased() == Self.liteValue {
            self = .liteFamily
        } else if trimmed.hasPrefix(Self.namedPrefix) {
            let name = String(trimmed.dropFirst(Self.namedPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            self = name.isEmpty ? .followAppSettings : .named(name)
        } else {
            self = .named(trimmed)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(storageValue: raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageValue)
    }

    var localizedDescription: String {
        switch self {
        case .followAppSettings:
            return NSLocalizedString("Follow App Settings", comment: "")
        case .standard:
            return NSLocalizedString("Default Strategy", comment: "")
        case .liteFamily:
            return "ProtobufLite / ProtobufLite3"
        case let .named(name):
            return name
        }
    }

    var injectorPreference: InjectorV3.HostPreference? {
        switch self {
        case .followAppSettings:
            return nil
        case .standard:
            return .standard
        case .liteFamily:
            return .liteFamily
        case let .named(name):
            return .named(name)
        }
    }
}

enum AutoInjectTriggerSource: String, Codable {
    case folderWatch
    case manualScan
    case httpPush
    case httpTrigger
    case urlScheme
    case appUpdateRestore
    case appUpdateDaemon

    var localizedTitle: String {
        switch self {
        case .folderWatch:
            return NSLocalizedString("Folder Watch", comment: "")
        case .manualScan:
            return NSLocalizedString("Manual Scan", comment: "")
        case .httpPush:
            return NSLocalizedString("HTTP Push", comment: "")
        case .httpTrigger:
            return NSLocalizedString("HTTP Trigger", comment: "")
        case .urlScheme:
            return NSLocalizedString("URL Scheme", comment: "")
        case .appUpdateRestore:
            return NSLocalizedString("App Update Restore", comment: "")
        case .appUpdateDaemon:
            return NSLocalizedString("Background Daemon", comment: "")
        }
    }
}

struct AutoInjectRule: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var sourceKind: AutoInjectSourceKind
    var sourcePath: String
    var bookmarkData: Data?
    var filenamePattern: String
    var useSubfolderAsBundleID: Bool
    var targetBundleIDs: [String]
    var hostOverride: AutoInjectHostOverride
    var replaceExisting: Bool
    var relaunchAfterInject: Bool

    var lastInjectedFileHash: String?
    var lastFailedFileHash: String?
    var lastInjectedHashByKey: [String: String]
    var lastFailedHashByKey: [String: String]
    /// All SHA-256 hashes already injected by this rule (prevents repeat/ping-pong injection forever).
    var injectedHashes: [String]
    /// Per-filename SHA-256 hash map for quick lookup & history clarity.
    var injectedHashByFileName: [String: String]
    /// Per-target-bundle-ID SHA-256 hash registry so adding a new target app never falsely skips it.
    var injectedHashesByBid: [String: [String]]
    /// Per-candidate-hash expanded asset filenames so manual plug-in removal is accurately detected.
    var injectedAssetsByHash: [String: [String]]
    var lastInjectedFileName: String?
    var lastInjectedDate: Date?
    var lastInjectedAssetsByBid: [String: [String]]
    var lastErrorMessage: String?
    var autoCreated: Bool

    private static let maxTrackedHashes = 200

    init(
        id: UUID = UUID(),
        name: String = "",
        isEnabled: Bool = true,
        sourceKind: AutoInjectSourceKind = .folder,
        sourcePath: String = "",
        bookmarkData: Data? = nil,
        filenamePattern: String = "",
        useSubfolderAsBundleID: Bool = false,
        targetBundleIDs: [String] = [],
        hostOverride: AutoInjectHostOverride = .followAppSettings,
        replaceExisting: Bool = true,
        relaunchAfterInject: Bool = false,
        lastInjectedFileHash: String? = nil,
        lastFailedFileHash: String? = nil,
        lastInjectedHashByKey: [String: String] = [:],
        lastFailedHashByKey: [String: String] = [:],
        injectedHashes: [String] = [],
        injectedHashByFileName: [String: String] = [:],
        injectedHashesByBid: [String: [String]] = [:],
        injectedAssetsByHash: [String: [String]] = [:],
        lastInjectedFileName: String? = nil,
        lastInjectedDate: Date? = nil,
        lastInjectedAssetsByBid: [String: [String]] = [:],
        lastErrorMessage: String? = nil,
        autoCreated: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.sourceKind = sourceKind
        self.sourcePath = sourcePath
        self.bookmarkData = bookmarkData
        self.filenamePattern = filenamePattern
        self.useSubfolderAsBundleID = useSubfolderAsBundleID
        self.targetBundleIDs = targetBundleIDs
        self.hostOverride = hostOverride
        self.replaceExisting = replaceExisting
        self.relaunchAfterInject = relaunchAfterInject
        self.lastInjectedFileHash = lastInjectedFileHash
        self.lastFailedFileHash = lastFailedFileHash
        self.lastInjectedHashByKey = lastInjectedHashByKey
        self.lastFailedHashByKey = lastFailedHashByKey
        self.injectedHashes = injectedHashes
        self.injectedHashByFileName = injectedHashByFileName
        self.injectedHashesByBid = injectedHashesByBid
        self.injectedAssetsByHash = injectedAssetsByHash
        self.lastInjectedFileName = lastInjectedFileName
        self.lastInjectedDate = lastInjectedDate
        self.lastInjectedAssetsByBid = lastInjectedAssetsByBid
        self.lastErrorMessage = lastErrorMessage
        self.autoCreated = autoCreated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        sourceKind = try c.decodeIfPresent(AutoInjectSourceKind.self, forKey: .sourceKind) ?? .folder
        sourcePath = try c.decodeIfPresent(String.self, forKey: .sourcePath) ?? ""
        bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        filenamePattern = try c.decodeIfPresent(String.self, forKey: .filenamePattern) ?? ""
        useSubfolderAsBundleID = try c.decodeIfPresent(Bool.self, forKey: .useSubfolderAsBundleID) ?? false
        targetBundleIDs = try c.decodeIfPresent([String].self, forKey: .targetBundleIDs) ?? []
        hostOverride = try c.decodeIfPresent(AutoInjectHostOverride.self, forKey: .hostOverride) ?? .followAppSettings
        replaceExisting = try c.decodeIfPresent(Bool.self, forKey: .replaceExisting) ?? true
        relaunchAfterInject = try c.decodeIfPresent(Bool.self, forKey: .relaunchAfterInject) ?? false
        lastInjectedFileHash = try c.decodeIfPresent(String.self, forKey: .lastInjectedFileHash)
        lastFailedFileHash = try c.decodeIfPresent(String.self, forKey: .lastFailedFileHash)
        lastInjectedHashByKey = try c.decodeIfPresent([String: String].self, forKey: .lastInjectedHashByKey) ?? [:]
        lastFailedHashByKey = try c.decodeIfPresent([String: String].self, forKey: .lastFailedHashByKey) ?? [:]
        var decodedHashes = try c.decodeIfPresent([String].self, forKey: .injectedHashes) ?? []
        var decodedByFile = try c.decodeIfPresent([String: String].self, forKey: .injectedHashByFileName) ?? [:]
        var decodedByBid = try c.decodeIfPresent([String: [String]].self, forKey: .injectedHashesByBid) ?? [:]
        let decodedAssetsByHash = try c.decodeIfPresent([String: [String]].self, forKey: .injectedAssetsByHash) ?? [:]
        lastInjectedFileName = try c.decodeIfPresent(String.self, forKey: .lastInjectedFileName)
        lastInjectedDate = try c.decodeIfPresent(Date.self, forKey: .lastInjectedDate)
        lastInjectedAssetsByBid = try c.decodeIfPresent([String: [String]].self, forKey: .lastInjectedAssetsByBid) ?? [:]
        lastErrorMessage = try c.decodeIfPresent(String.self, forKey: .lastErrorMessage)
        autoCreated = try c.decodeIfPresent(Bool.self, forKey: .autoCreated) ?? false

        // Migrate legacy single-hash fields into the multi-file hash registry
        if let legacyHash = lastInjectedFileHash, !legacyHash.isEmpty, !decodedHashes.contains(legacyHash) {
            decodedHashes.append(legacyHash)
        }
        for (_, h) in lastInjectedHashByKey where !h.isEmpty && !decodedHashes.contains(h) {
            decodedHashes.append(h)
        }
        if let fileName = lastInjectedFileName, !fileName.isEmpty,
           let legacyHash = lastInjectedFileHash, !legacyHash.isEmpty,
           decodedByFile[fileName] == nil
        {
            decodedByFile[fileName] = legacyHash
        }
        // Migrate legacy global hashes to known already-injected target bundle IDs
        if decodedByBid.isEmpty && !decodedHashes.isEmpty {
            let legacyTargets: [String]
            if !lastInjectedAssetsByBid.isEmpty {
                legacyTargets = Array(lastInjectedAssetsByBid.keys)
            } else if lastInjectedDate != nil {
                legacyTargets = targetBundleIDs
            } else {
                legacyTargets = []
            }
            for bid in legacyTargets {
                decodedByBid[bid] = decodedHashes
            }
        }
        injectedHashes = decodedHashes
        injectedHashByFileName = decodedByFile
        injectedHashesByBid = decodedByBid
        injectedAssetsByHash = decodedAssetsByHash
        pruneHashRegistries()
    }

    func hasInjected(fileName: String, hash: String) -> Bool {
        if injectedHashByFileName[fileName] == hash {
            return true
        }
        return injectedHashes.contains(hash)
    }

    func hasInjected(fileName: String, hash: String, forBid bid: String) -> Bool {
        if let bidHashes = injectedHashesByBid[bid] {
            return bidHashes.contains(hash)
        }
        return false
    }

    mutating func recordInjected(fileName: String, hash: String) {
        Self.appendHash(hash, to: &injectedHashes)
        injectedHashByFileName[fileName] = hash
        lastInjectedFileHash = hash
        lastInjectedHashByKey["default"] = hash
        lastInjectedFileName = fileName
        lastInjectedDate = Date()
        lastFailedFileHash = nil
        lastErrorMessage = nil
        pruneHashRegistries()
    }

    mutating func recordInjected(
        fileName: String,
        hash: String,
        forBid bid: String,
        assetNames: [String] = []
    ) {
        var bidHashes = injectedHashesByBid[bid] ?? []
        Self.appendHash(hash, to: &bidHashes)
        injectedHashesByBid[bid] = bidHashes

        Self.appendHash(hash, to: &injectedHashes)
        injectedHashByFileName[fileName] = hash
        if !assetNames.isEmpty {
            injectedAssetsByHash[hash] = assetNames
        }
        lastInjectedFileHash = hash
        lastInjectedHashByKey["default"] = hash
        lastInjectedFileName = fileName
        lastInjectedDate = Date()
        lastFailedFileHash = nil
        lastErrorMessage = nil
        pruneHashRegistries()
    }

    /// Records a superseded older build from the same version family without overwriting
    /// `lastInjectedFileHash` or `lastInjectedFileName`.
    mutating func recordSuperseded(fileName: String, hash: String, forBid bid: String? = nil) {
        if let bid {
            var bidHashes = injectedHashesByBid[bid] ?? []
            Self.appendHash(hash, to: &bidHashes)
            injectedHashesByBid[bid] = bidHashes
        }
        Self.appendHash(hash, to: &injectedHashes)
        injectedHashByFileName[fileName] = hash
        pruneHashRegistries()
    }

    private static func appendHash(_ hash: String, to list: inout [String]) {
        guard !hash.isEmpty else { return }
        if let existingIdx = list.firstIndex(of: hash) {
            list.remove(at: existingIdx)
        }
        list.append(hash)
        if list.count > Self.maxTrackedHashes {
            list.removeFirst(list.count - Self.maxTrackedHashes)
        }
    }

    private mutating func pruneHashRegistries() {
        if injectedHashes.count > Self.maxTrackedHashes {
            injectedHashes.removeFirst(injectedHashes.count - Self.maxTrackedHashes)
        }
        var validHashes = Set(injectedHashes)
        for bid in Array(injectedHashesByBid.keys) {
            guard var list = injectedHashesByBid[bid] else { continue }
            if list.count > Self.maxTrackedHashes {
                list.removeFirst(list.count - Self.maxTrackedHashes)
                injectedHashesByBid[bid] = list
            }
            validHashes.formUnion(list)
        }

        injectedHashByFileName = injectedHashByFileName.filter { validHashes.contains($0.value) }
        if injectedHashByFileName.count > Self.maxTrackedHashes {
            let keepName = lastInjectedFileName
            let recentHashRank: [String: Int] = Dictionary(
                injectedHashes.enumerated().map { ($0.element, $0.offset) },
                uniquingKeysWith: { _, latest in latest }
            )
            let sortedEntries = injectedHashByFileName.sorted { lhs, rhs in
                if lhs.key == keepName { return true }
                if rhs.key == keepName { return false }
                let lRank = recentHashRank[lhs.value] ?? -1
                let rRank = recentHashRank[rhs.value] ?? -1
                if lRank != rRank { return lRank > rRank }
                return lhs.key < rhs.key
            }
            injectedHashByFileName = Dictionary(
                uniqueKeysWithValues: sortedEntries.prefix(Self.maxTrackedHashes).map { ($0.key, $0.value) }
            )
        }

        injectedAssetsByHash = injectedAssetsByHash.filter { validHashes.contains($0.key) }
        if injectedAssetsByHash.count > Self.maxTrackedHashes {
            let keepHashes = Set(injectedHashes.suffix(Self.maxTrackedHashes))
            injectedAssetsByHash = injectedAssetsByHash.filter { keepHashes.contains($0.key) }
        }
    }

    mutating func resetInjectedHistory() {
        injectedHashes.removeAll()
        injectedHashByFileName.removeAll()
        injectedHashesByBid.removeAll()
        injectedAssetsByHash.removeAll()
        lastInjectedFileHash = nil
        lastFailedFileHash = nil
        lastInjectedHashByKey.removeAll()
        lastFailedHashByKey.removeAll()
        lastInjectedFileName = nil
        lastInjectedDate = nil
        lastInjectedAssetsByBid.removeAll()
        lastErrorMessage = nil
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if !sourcePath.isEmpty {
            return URL(fileURLWithPath: sourcePath).lastPathComponent
        }
        if let firstBid = targetBundleIDs.first {
            return firstBid
        }
        return NSLocalizedString("Untitled Rule", comment: "")
    }

    var shortSourceDescription: String {
        switch sourceKind {
        case .pushOnly:
            return NSLocalizedString("Triggered via HTTP / URL Scheme", comment: "")
        case .file:
            return sourcePath.isEmpty ? NSLocalizedString("No file selected", comment: "") : sourcePath
        case .folder:
            if sourcePath.isEmpty {
                return NSLocalizedString("No folder selected", comment: "")
            }
            let trimmedPattern = filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if useSubfolderAsBundleID {
                return "\(sourcePath) (<bundleID>/...)"
            }
            if !trimmedPattern.isEmpty {
                return "\(sourcePath) (\(trimmedPattern))"
            }
            return sourcePath
        }
    }
}

struct AutoInjectSettings: Codable, Equatable {
    var autoRememberOnInject: Bool
    var httpServerEnabled: Bool
    var httpPort: UInt16
    var httpToken: String
    var autoScanOnForeground: Bool
    var foregroundPollingEnabled: Bool
    var pollingIntervalSeconds: Double
    var sendLocalNotification: Bool
    var autoRestoreOnAppUpdate: Bool
    var backgroundDaemonEnabled: Bool

    init(
        autoRememberOnInject: Bool = false,
        httpServerEnabled: Bool = false,
        httpPort: UInt16 = 18080,
        httpToken: String = "",
        autoScanOnForeground: Bool = false,
        foregroundPollingEnabled: Bool = false,
        pollingIntervalSeconds: Double = 3.0,
        sendLocalNotification: Bool = false,
        autoRestoreOnAppUpdate: Bool = false,
        backgroundDaemonEnabled: Bool = false
    ) {
        self.autoRememberOnInject = autoRememberOnInject
        self.httpServerEnabled = httpServerEnabled
        self.httpPort = httpPort
        self.httpToken = httpToken
        self.autoScanOnForeground = autoScanOnForeground
        self.foregroundPollingEnabled = foregroundPollingEnabled
        self.pollingIntervalSeconds = pollingIntervalSeconds
        self.sendLocalNotification = sendLocalNotification
        self.autoRestoreOnAppUpdate = autoRestoreOnAppUpdate
        self.backgroundDaemonEnabled = backgroundDaemonEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoRememberOnInject = try c.decodeIfPresent(Bool.self, forKey: .autoRememberOnInject) ?? false
        httpServerEnabled = try c.decodeIfPresent(Bool.self, forKey: .httpServerEnabled) ?? false
        httpPort = try c.decodeIfPresent(UInt16.self, forKey: .httpPort) ?? 18080
        httpToken = try c.decodeIfPresent(String.self, forKey: .httpToken) ?? ""
        autoScanOnForeground = false
        foregroundPollingEnabled = false
        pollingIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .pollingIntervalSeconds) ?? 3.0
        sendLocalNotification = try c.decodeIfPresent(Bool.self, forKey: .sendLocalNotification) ?? false
        autoRestoreOnAppUpdate = try c.decodeIfPresent(Bool.self, forKey: .autoRestoreOnAppUpdate) ?? false
        backgroundDaemonEnabled = try c.decodeIfPresent(Bool.self, forKey: .backgroundDaemonEnabled) ?? false
    }
}

struct AppUpdateRestoreSnapshot: Codable, Identifiable, Equatable {
    var id: String { bid }

    var bid: String
    var appName: String
    /// Canonical `.app` bundle path when plug-ins were last active (App Store updates assign a new container UUID).
    var lastBundlePath: String
    var lastShortVersion: String?
    var lastBundleVersion: String?
    var lastExecutableMtime: TimeInterval?
    /// Exact plug-in filenames that were enabled before any App Store update.
    var lastEnabledPlugIns: [String]
    /// Per-app InjectorV3 options mirrored here so the background daemon works reliably across processes.
    var useWeakReference: Bool
    var preferMainExecutable: Bool
    var useFrameworkEnumerationFallback: Bool
    var injectStrategyRaw: String
    /// Set to true when the user manually tapped "Disable All" so auto-restore never re-enables intentionally disabled plug-ins.
    var explicitlyDisabledAll: Bool
    /// Fingerprint of an updated app version where auto-restore failed, preventing retry loops on the same broken version.
    var lastFailedFingerprint: String?
    var lastFailedMessage: String?
    var lastRestoredDate: Date?
    var updatedAt: Date

    init(
        bid: String,
        appName: String,
        lastBundlePath: String,
        lastShortVersion: String? = nil,
        lastBundleVersion: String? = nil,
        lastExecutableMtime: TimeInterval? = nil,
        lastEnabledPlugIns: [String] = [],
        useWeakReference: Bool = true,
        preferMainExecutable: Bool = false,
        useFrameworkEnumerationFallback: Bool = true,
        injectStrategyRaw: String = InjectorV3.Strategy.lexicographic.rawValue,
        explicitlyDisabledAll: Bool = false,
        lastFailedFingerprint: String? = nil,
        lastFailedMessage: String? = nil,
        lastRestoredDate: Date? = nil,
        updatedAt: Date = Date()
    ) {
        self.bid = bid
        self.appName = appName
        self.lastBundlePath = lastBundlePath
        self.lastShortVersion = lastShortVersion
        self.lastBundleVersion = lastBundleVersion
        self.lastExecutableMtime = lastExecutableMtime
        self.lastEnabledPlugIns = lastEnabledPlugIns
        self.useWeakReference = useWeakReference
        self.preferMainExecutable = preferMainExecutable
        self.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
        self.injectStrategyRaw = injectStrategyRaw
        self.explicitlyDisabledAll = explicitlyDisabledAll
        self.lastFailedFingerprint = lastFailedFingerprint
        self.lastFailedMessage = lastFailedMessage
        self.lastRestoredDate = lastRestoredDate
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bid = try c.decode(String.self, forKey: .bid)
        appName = try c.decodeIfPresent(String.self, forKey: .appName) ?? bid
        lastBundlePath = try c.decodeIfPresent(String.self, forKey: .lastBundlePath) ?? ""
        lastShortVersion = try c.decodeIfPresent(String.self, forKey: .lastShortVersion)
        lastBundleVersion = try c.decodeIfPresent(String.self, forKey: .lastBundleVersion)
        lastExecutableMtime = try c.decodeIfPresent(TimeInterval.self, forKey: .lastExecutableMtime)
        lastEnabledPlugIns = try c.decodeIfPresent([String].self, forKey: .lastEnabledPlugIns) ?? []
        useWeakReference = try c.decodeIfPresent(Bool.self, forKey: .useWeakReference) ?? true
        preferMainExecutable = try c.decodeIfPresent(Bool.self, forKey: .preferMainExecutable) ?? false
        useFrameworkEnumerationFallback = try c.decodeIfPresent(Bool.self, forKey: .useFrameworkEnumerationFallback) ?? true
        injectStrategyRaw = try c.decodeIfPresent(String.self, forKey: .injectStrategyRaw) ?? InjectorV3.Strategy.lexicographic.rawValue
        explicitlyDisabledAll = try c.decodeIfPresent(Bool.self, forKey: .explicitlyDisabledAll) ?? false
        lastFailedFingerprint = try c.decodeIfPresent(String.self, forKey: .lastFailedFingerprint)
        lastFailedMessage = try c.decodeIfPresent(String.self, forKey: .lastFailedMessage)
        lastRestoredDate = try c.decodeIfPresent(Date.self, forKey: .lastRestoredDate)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

struct AppUpdateRestoreOutcome: Equatable {
    let bid: String
    let appName: String
    let version: String?
    let restoredPlugIns: [String]
    let success: Bool
    let message: String
    let logFilePath: String?
}

struct AutoInjectRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var date: Date
    var triggerSource: AutoInjectTriggerSource
    var ruleName: String?
    var fileName: String
    var targetBid: String
    var targetAppName: String
    var success: Bool
    var message: String
    var logFilePath: String?

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        triggerSource: AutoInjectTriggerSource,
        ruleName: String? = nil,
        fileName: String,
        targetBid: String,
        targetAppName: String,
        success: Bool,
        message: String,
        logFilePath: String? = nil
    ) {
        self.id = id
        self.date = date
        self.triggerSource = triggerSource
        self.ruleName = ruleName
        self.fileName = fileName
        self.targetBid = targetBid
        self.targetAppName = targetAppName
        self.success = success
        self.message = message
        self.logFilePath = logFilePath
    }
}

struct AutoInjectTargetOutcome: Codable {
    let bundleId: String
    let appName: String
    let fileName: String
    let success: Bool
    let message: String
    let injectedAssets: [String]
}

struct AutoInjectBatchResponse: Codable {
    let ok: Bool
    let message: String
    let results: [AutoInjectTargetOutcome]
}

struct AutoInjectAppSummary: Codable {
    let name: String
    let bundleId: String
    let version: String?
    let type: String
    let isInjected: Bool
}

struct AutoInjectRuleSummary: Codable {
    let id: String
    let name: String
    let isEnabled: Bool
    let sourceKind: String
    let sourcePath: String
    let filenamePattern: String
    let targetBundleIDs: [String]
    let replaceExisting: Bool
    let relaunchAfterInject: Bool
    let lastInjectedFileName: String?
    let lastInjectedDate: String?
}
