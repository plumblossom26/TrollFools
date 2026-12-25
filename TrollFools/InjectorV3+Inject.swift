//
//  InjectorV3+Inject.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import CocoaLumberjackSwift
import Foundation

extension InjectorV3 {
    enum Strategy: String, CaseIterable {
        case lexicographic
        case fast
        case preorder
        case postorder

        var localizedDescription: String {
            switch self {
            case .lexicographic: NSLocalizedString("Lexicographic", comment: "")
            case .fast: NSLocalizedString("Fast", comment: "")
            case .preorder: NSLocalizedString("Pre-order", comment: "")
            case .postorder: NSLocalizedString("Post-order", comment: "")
            }
        }
    }

    enum HostPreference: Equatable, Hashable, Codable {
        case standard
        case liteFamily
        case named(String)

        static let standardStorageValue = "standard"
        static let liteFamilyStorageValue = "lite"
        static let namedStoragePrefix = "named:"

        var storageValue: String {
            switch self {
            case .standard:
                return Self.standardStorageValue
            case .liteFamily:
                return Self.liteFamilyStorageValue
            case .named(let name):
                return Self.namedStoragePrefix + name
            }
        }

        init(storageValue: String) {
            if storageValue == Self.liteFamilyStorageValue {
                self = .liteFamily
            } else if storageValue.hasPrefix(Self.namedStoragePrefix) {
                let name = String(storageValue.dropFirst(Self.namedStoragePrefix.count))
                self = name.isEmpty ? .standard : .named(name)
            } else {
                self = .standard
            }
        }

        var localizedDescription: String {
            displayName(in: nil)
        }

        /// Lite 家族按这个 App 里实际存在的框架来写。没有包信息时用 ProtobufLite，不把 3 写死。
        func displayName(in bundleURL: URL?) -> String {
            switch self {
            case .standard:
                return NSLocalizedString("Default Strategy", comment: "")
            case .liteFamily:
                guard let bundleURL else {
                    return "ProtobufLite"
                }
                return InjectorV3.liteFamilyDisplayName(in: bundleURL)
            case .named(let name):
                return name
            }
        }
    }

    /// 和 `locateLiteFamilyHost` 同一顺序：有 ProtobufLite3 才叫这个名字，否则是 ProtobufLite。
    static func liteFamilyDisplayName(in bundleURL: URL) -> String {
        let names = Set(availableDependencyHostNames(in: bundleURL))
        if names.contains("ProtobufLite3.framework") {
            return "ProtobufLite3"
        }
        return "ProtobufLite"
    }

    // MARK: - Instance Methods

    func inject(_ assetURLs: [URL], shouldPersist: Bool) throws {
        try inject(assetURLs, shouldPersist: shouldPersist, hostPreferences: [:])
    }

    func injectUsingStoredHosts(_ assetURLs: [URL], shouldPersist: Bool) throws {
        try inject(
            assetURLs,
            shouldPersist: shouldPersist,
            hostPreferences: storedHostPreferences(forAssetNames: assetURLs.map(\.lastPathComponent))
        )
    }

    func inject(_ assetURLs: [URL], shouldPersist: Bool, hostPreferences: [String: HostPreference]) throws {
        didUseMachOEnumerationFallback = false
        let prepared = try preprocessAssets(assetURLs, hostPreferences: hostPreferences)

        guard !prepared.urls.isEmpty else {
            throw Error.generic(NSLocalizedString("No valid plug-ins found.", comment: ""))
        }
        terminateApp()

        let bundleAssets = prepared.urls.filter { $0.pathExtension.lowercased() == "bundle" }
        let binaryAssets = prepared.urls.filter {
            let ext = $0.pathExtension.lowercased()
            return ext == "dylib" || ext == "framework"
        }

        let installedBundles = try injectBundles(bundleAssets)

        do {
            try injectDylibsAndFrameworks(
                binaryAssets,
                hostPreferences: prepared.hostPreferences
            )
        } catch {
            rollbackBundles(installedBundles)
            throw error
        }

        if shouldPersist {
            try persist(prepared.urls)
            persistHostPreferences(prepared.hostPreferences)
        }
        recordLastUsedDates(for: prepared.urls)
        Self.unionLastEnabledPlugInNames(prepared.urls.map(\.lastPathComponent), bid: appID)
    }

    // MARK: - Private Methods

    fileprivate struct InstalledBundleRecord {
        let destinationURL: URL
        let previousSnapshotURL: URL?
    }

    fileprivate func injectBundles(_ assetURLs: [URL]) throws -> [InstalledBundleRecord] {
        guard !assetURLs.isEmpty else {
            return []
        }

        let snapshotDir = temporaryDirectoryURL.appendingPathComponent("BundleRollback-\(UUID().uuidString)", isDirectory: true)
        var installedRecords = [InstalledBundleRecord]()

        do {
            for assetURL in assetURLs {
                let targetURL = bundleURL.appendingPathComponent(assetURL.lastPathComponent)
                var previousSnapshotURL: URL?
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
                    let snapURL = snapshotDir.appendingPathComponent(assetURL.lastPathComponent)
                    try cmdCopy(from: targetURL, to: snapURL, clone: true, overwrite: true)
                    previousSnapshotURL = snapURL
                }

                try cmdCopy(from: assetURL, to: targetURL, clone: true, overwrite: true)
                try cmdChangeOwnerToInstalld(targetURL, recursively: true)
                installedRecords.append(InstalledBundleRecord(
                    destinationURL: targetURL,
                    previousSnapshotURL: previousSnapshotURL
                ))
            }
            return installedRecords
        } catch {
            rollbackBundles(installedRecords)
            throw error
        }
    }

    fileprivate func rollbackBundles(_ records: [InstalledBundleRecord]) {
        for record in records.reversed() {
            try? cmdRemove(record.destinationURL, recursively: true)
            if let snapshotURL = record.previousSnapshotURL {
                try? cmdCopy(from: snapshotURL, to: record.destinationURL, clone: true, overwrite: true)
                try? cmdChangeOwnerToInstalld(record.destinationURL, recursively: true)
            }
        }
    }

    fileprivate func injectDylibsAndFrameworks(_ assetURLs: [URL], hostPreferences: [String: HostPreference]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        try assetURLs.forEach {
            try standardizeLoadCommandDylibToSubstrate($0)
            // A plug-in that does not link CydiaSubstrate never reaches install_name_tool,
            // so the later ct_bypass would skip ldid. ct_bypass does not add the missing
            // __LINKEDIT tail page hash, and mapping that plug-in SIGKILLs the app
            // (CODESIGNING: Invalid Page). Resign the plug-in itself here. Do not do this
            // for an encrypted host: that signature is what ct_bypass has to keep.
            try applyCoreTrustBypass($0, normalizeSignature: true)
        }

        let substrateFwkURL = try prepareSubstrate()
        let groups = try groupedAssetsByHost(assetURLs, hostPreferences: hostPreferences)
        guard !groups.isEmpty else {
            DDLogError("All Mach-Os are protected", ddlog: logger)

            throw Error.generic(NSLocalizedString("No eligible framework found.\n\nIt is usually not a bug with TrollFools itself, but rather with the target app. You may re-install that from App Store. You can’t use TrollFools with apps installed via “Asspp” or tweaks like “NoAppThinning”.", comment: ""))
        }

        let resourceURLs: [URL] = [substrateFwkURL] + assetURLs
        let hosts = Array(groups.keys)

        let hostSnapshotDir = temporaryDirectoryURL.appendingPathComponent("HostRollback-\(UUID().uuidString)", isDirectory: true)
        var preExistingHostSnapshots = [(hostURL: URL, snapshotURL: URL)]()
        var newlyBackedUpHosts = [URL]()

        let frameworksExistedBefore = FileManager.default.fileExists(atPath: frameworksDirectoryURL.path)
        let preExistingDestinationPaths = Set(
            resourceURLs
                .map { frameworksDirectoryURL.appendingPathComponent($0.lastPathComponent) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
                .map(\.path)
        )
        var installedDestinationURLs = [URL]()

        do {
            for (index, host) in hosts.enumerated() {
                DDLogInfo("Injection host \(host.path) ← \(groups[host]?.map(\.lastPathComponent) ?? [])", ddlog: logger)
                if hasAlternate(host) {
                    try FileManager.default.createDirectory(at: hostSnapshotDir, withIntermediateDirectories: true)
                    let snapshotURL = hostSnapshotDir.appendingPathComponent("\(index)_\(host.lastPathComponent)")
                    try cmdCopy(from: host, to: snapshotURL, overwrite: true)
                    preExistingHostSnapshots.append((hostURL: host, snapshotURL: snapshotURL))
                } else {
                    try makeAlternate(host)
                    newlyBackedUpHosts.append(host)
                }
            }

            try copyfiles(
                resourceURLs,
                preExistingPaths: preExistingDestinationPaths,
                newlyInstalledURLs: &installedDestinationURLs
            )

            for (host, assets) in groups {
                for assetURL in assets {
                    try insertLoadCommandOfAsset(assetURL, to: host)
                }
                try applyCoreTrustBypass(host)
            }
        } catch {
            for snapshot in preExistingHostSnapshots {
                try? cmdMove(from: snapshot.snapshotURL, to: snapshot.hostURL, overwrite: true)
                try? cmdChangeOwnerToInstalld(snapshot.hostURL, recursively: false)
            }
            for host in newlyBackedUpHosts {
                try? restoreAlternate(host)
            }
            try? batchRemove(installedDestinationURLs)
            if !frameworksExistedBefore,
               let remaining = try? FileManager.default.contentsOfDirectory(atPath: frameworksDirectoryURL.path),
               remaining.isEmpty
            {
                try? cmdRemove(frameworksDirectoryURL, recursively: true)
            }
            throw error
        }
    }

    fileprivate func groupedAssetsByHost(_ assetURLs: [URL], hostPreferences: [String: HostPreference]) throws -> [URL: [URL]] {
        var automaticAssets = [URL]()
        var groups = [URL: [URL]]()

        for assetURL in assetURLs {
            switch hostPreferences[assetURL.lastPathComponent] ?? .standard {
            case .standard:
                automaticAssets.append(assetURL)
            case .liteFamily:
                let host = try locateLiteFamilyHost()
                try requireInjectableHost(host)
                groups[host, default: []].append(assetURL)
            case .named(let name):
                guard let host = locateNamedHost(name) else {
                    throw Error.generic(String(format: NSLocalizedString("Unable to locate injection host: %@", comment: ""), name))
                }
                try requireInjectableHost(host)
                groups[host, default: []].append(assetURL)
            }
        }

        if !automaticAssets.isEmpty {
            let targetMachOs = try locateInjectionHosts()
            guard !targetMachOs.isEmpty else {
                throw Error.generic(NSLocalizedString("No eligible framework found.\n\nIt is usually not a bug with TrollFools itself, but rather with the target app. You may re-install that from App Store. You can’t use TrollFools with apps installed via “Asspp” or tweaks like “NoAppThinning”.", comment: ""))
            }
            DDLogInfo("Injection hosts \(targetMachOs.map(\.path))", ddlog: logger)
            for targetMachO in targetMachOs {
                groups[targetMachO, default: []].append(contentsOf: automaticAssets)
            }
        }

        return groups
    }

    // MARK: - Core Trust

    fileprivate func applyCoreTrustBypass(_ target: URL, normalizeSignature: Bool = false) throws {
        let isFramework = checkIsBundle(target)

        let machO: URL
        if isFramework {
            machO = try locateExecutableInBundle(target)
        } else {
            machO = target
        }

        if normalizeSignature {
            try cmdPseudoSign(machO, force: true)
        }
        try cmdCoreTrustBypass(machO, teamID: teamID)
        try cmdChangeOwnerToInstalld(target, recursively: isFramework)
    }

    // MARK: - Cydia Substrate

    fileprivate static let substrateZipURL = findResource(substrateFwkName, fileExtension: "zip")

    fileprivate func prepareSubstrate() throws -> URL {
        let stagingDir = temporaryDirectoryURL.appendingPathComponent("Substrate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try FileManager.default.unzipItem(at: Self.substrateZipURL, to: stagingDir)

        let fwkURL = stagingDir.appendingPathComponent(Self.substrateFwkName)
        try markBundlesAsInjected([fwkURL], privileged: false)

        let machO = fwkURL.appendingPathComponent(Self.substrateName)

        try cmdCoreTrustBypass(machO, teamID: teamID)
        try cmdChangeOwnerToInstalld(fwkURL, recursively: true)

        return fwkURL
    }

    fileprivate func standardizeLoadCommandDylibToSubstrate(_ assetURL: URL) throws {
        let isFramework = checkIsBundle(assetURL)
        let machO: URL
        if isFramework {
            machO = try locateExecutableInBundle(assetURL)
        } else {
            machO = assetURL
        }

        let targetPath = isFramework
            ? "@loader_path/../\(Self.substrateFwkName)/\(Self.substrateName)"
            : "@loader_path/\(Self.substrateFwkName)/\(Self.substrateName)"

        let dylibs = try loadedDylibsOfMachO(machO)
        for dylib in dylibs {
            guard dylib != targetPath else {
                continue
            }
            if Self.ignoredDylibAndFrameworkNames.firstIndex(where: { dylib.lowercased().hasSuffix("/\($0)") }) != nil {
                try cmdChangeLoadCommandDylib(machO, from: dylib, to: targetPath)
            }
        }
    }

    // MARK: - Load Commands

    func loadCommandNameOfAsset(_ assetURL: URL) throws -> String {
        var name = "@rpath/"
        let lowerExt = assetURL.pathExtension.lowercased()

        if checkIsBundle(assetURL) {
            guard lowerExt == "framework" else {
                throw Error.generic(String(format: NSLocalizedString("Unsupported plug-in type: %@", comment: ""), assetURL.lastPathComponent))
            }
            let machO = try locateExecutableInBundle(assetURL)
            name += machO.pathComponents.suffix(2).joined(separator: "/") // @rpath/XXX.framework/XXX
            guard name.lowercased().contains(".framework/") else {
                throw Error.generic(String(format: NSLocalizedString("Invalid framework plug-in: %@", comment: ""), assetURL.lastPathComponent))
            }
        } else {
            guard lowerExt == "dylib" else {
                throw Error.generic(String(format: NSLocalizedString("Unsupported plug-in type: %@", comment: ""), assetURL.lastPathComponent))
            }
            name += assetURL.lastPathComponent
            guard name.lowercased().hasSuffix(".dylib") else {
                throw Error.generic(String(format: NSLocalizedString("Invalid dynamic library plug-in: %@", comment: ""), assetURL.lastPathComponent))
            }
        }

        return name
    }

    fileprivate func insertLoadCommandOfAsset(_ assetURL: URL, to target: URL) throws {
        let name = try loadCommandNameOfAsset(assetURL)

        try cmdInsertLoadCommandRuntimePath(target, name: "@executable_path/Frameworks")
        try cmdInsertLoadCommandDylib(target, name: name, weak: useWeakReference)
        try standardizeLoadCommandDylib(target, to: name)
    }

    fileprivate func standardizeLoadCommandDylib(_ target: URL, to name: String) throws {
        guard name.hasPrefix("@rpath/") else {
            return
        }

        let itemName = String(name.dropFirst(7))
        let dylibs = try loadedDylibsOfMachO(target)

        for dylib in dylibs {
            if dylib != name && dylib.hasSuffix("/" + itemName) {
                try cmdChangeLoadCommandDylib(target, from: dylib, to: name)
            }
        }
    }

    // MARK: - Path Clone

    fileprivate func copyfiles(
        _ assetURLs: [URL],
        preExistingPaths: Set<String>,
        newlyInstalledURLs: inout [URL]
    ) throws {
        if !FileManager.default.fileExists(atPath: frameworksDirectoryURL.path) {
            try cmdMakeDirectory(at: frameworksDirectoryURL, withIntermediateDirectories: true)
            try cmdChangeOwnerToInstalld(frameworksDirectoryURL, recursively: false)
        }

        for assetURL in assetURLs {
            let targetURL = frameworksDirectoryURL.appendingPathComponent(assetURL.lastPathComponent)
            try cmdCopy(from: assetURL, to: targetURL, clone: true, overwrite: true)
            if !preExistingPaths.contains(targetURL.path) {
                newlyInstalledURLs.append(targetURL)
            }
            try cmdChangeOwnerToInstalld(targetURL, recursively: checkIsDirectory(assetURL))
        }
    }

    fileprivate func batchRemove(_ assetURLs: [URL]) throws {
        try assetURLs.forEach {
            try cmdRemove($0, recursively: checkIsDirectory($0))
        }
    }

    // MARK: - Path Finder

    /// One host for a normal static-link hit. When Frameworks/ fallback is on, every
    /// decrypted framework reachable by name from the main executable is a host.
    /// A mention that exists only inside an unreferenced framework does not count:
    /// that file is never loaded, so neither is anything only it names. dyld maps the
    /// plug-in once. If the main executable yields no names, the scan is inconclusive
    /// and the single first candidate is kept.
    fileprivate func locateInjectionHosts() throws -> [URL] {
        let allMachOs = try frameworkMachOsInBundle(bundleURL)

        DDLogInfo("Mach-O scan: \(allMachOs.count) candidates in \(bundleURL.lastPathComponent)", ddlog: logger)

        var available: [URL] = []
        var encryptedCount = 0
        var unreadableCount = 0
        for (index, machO) in allMachOs.enumerated() {
            let fileSize = (try? machO.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)

            do {
                let isProtected = try isProtectedMachO(machO)
                if isProtected {
                    encryptedCount += 1
                    DDLogInfo("  [\(index + 1)/\(allMachOs.count)] ENCRYPTED \(machO.lastPathComponent) (\(sizeStr))", ddlog: logger)
                } else {
                    DDLogInfo("  [\(index + 1)/\(allMachOs.count)] AVAILABLE \(machO.lastPathComponent) (\(sizeStr))", ddlog: logger)
                    available.append(machO)
                }
            } catch {
                unreadableCount += 1
                DDLogError("  [\(index + 1)/\(allMachOs.count)] UNREADABLE \(machO.lastPathComponent) (\(sizeStr)): \(error)", ddlog: logger)
            }
        }

        let selected = preferredHosts(among: available)
        if selected.isEmpty {
            DDLogError(
                "No available Mach-O found: \(encryptedCount) encrypted, \(unreadableCount) unreadable, \(allMachOs.count - encryptedCount - unreadableCount) unavailable",
                ddlog: logger
            )
        } else {
            DDLogInfo("Selected Mach-Os: \(selected.map(\.lastPathComponent))", ddlog: logger)
        }
        return selected
    }

    fileprivate func preferredHosts(among available: [URL]) -> [URL] {
        guard let first = available.first else {
            return []
        }
        guard didUseMachOEnumerationFallback else {
            return [first]
        }

        let executablePath = (try? locateExecutableInBundle(bundleURL))?.resolvingSymlinksInPath().standardizedFileURL.path
        let frameworks = available.filter { $0.resolvingSymlinksInPath().standardizedFileURL.path != executablePath }
        guard frameworks.count > 1 else {
            return [first]
        }

        switch referencedFrameworks(among: frameworks) {
        case .inconclusive:
            DDLogWarn("Fallback reference scan was inconclusive; using a single host", ddlog: logger)
            return [first]
        case let .referenced(urls):
            guard !urls.isEmpty else {
                DDLogWarn(
                    "Fallback found no referenced framework; using a single host \(first.lastPathComponent)",
                    ddlog: logger
                )
                return [first]
            }
            let idleCount = frameworks.count - urls.count
            var hosts = urls
            if preferMainExecutable, let executablePath,
               let main = available.first(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == executablePath })
            {
                hosts.insert(main, at: 0)
            }
            DDLogWarn(
                "Fallback hosts \(hosts.map(\.lastPathComponent)); skipped \(idleCount) unreferenced frameworks",
                ddlog: logger
            )
            return hosts
        }
    }

    fileprivate enum FrameworkReferenceScan {
        case inconclusive
        case referenced([URL])
    }

    /// Reachable means the main executable names it, or a framework already reached does.
    /// The file's own install name does not count. No readable strings in the main
    /// executable means the scan cannot tell live files from idle ones.
    fileprivate func referencedFrameworks(among candidates: [URL]) -> FrameworkReferenceScan {
        var needles: [(path: String, needle: Data)] = []
        for url in candidates {
            guard let name = fallbackReferenceNeedle(for: url),
                  name.utf8.count >= Self.minimumReferenceNeedleUTF8Count
            else {
                continue
            }
            needles.append((url.resolvingSymlinksInPath().standardizedFileURL.path, Data(name.utf8)))
        }
        guard !needles.isEmpty else {
            return .inconclusive
        }
        guard let anchor = try? locateExecutableInBundle(bundleURL) else {
            return .inconclusive
        }

        let anchorPath = anchor.resolvingSymlinksInPath().standardizedFileURL.path
        let anchorBlobs = codeSearchBlobs(of: anchor)
        guard !anchorBlobs.isEmpty else {
            return .inconclusive
        }

        var blobsByPath = [anchorPath: anchorBlobs]
        for url in candidates {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard path != anchorPath else {
                continue
            }
            let blobs = codeSearchBlobs(of: url)
            if !blobs.isEmpty {
                blobsByPath[path] = blobs
            }
        }

        var live = Set<String>()
        var frontier = [anchorPath]
        while let path = frontier.popLast() {
            guard let blobs = blobsByPath[path] else {
                continue
            }
            for item in needles where item.path != path && !live.contains(item.path) {
                if blobs.contains(where: { dataContainsReference($0, needle: item.needle) }) {
                    live.insert(item.path)
                    frontier.append(item.path)
                }
            }
        }

        let referenced = candidates.filter { live.contains($0.resolvingSymlinksInPath().standardizedFileURL.path) }
        return .referenced(referenced)
    }

    fileprivate func fallbackReferenceNeedle(for machO: URL) -> String? {
        let ext = machO.pathExtension.lowercased()
        if ext == "dylib" {
            return machO.lastPathComponent
        }
        let parent = machO.deletingLastPathComponent().lastPathComponent
        if parent.lowercased().hasSuffix(".framework") {
            return parent
        }
        return nil
    }

    /// `Foo.framework` matches `@rpath/Foo.framework/Foo` and a trailing NUL.
    /// It does not match `MyFoo.framework` or `Foo.framework.dSYM`.
    fileprivate func dataContainsReference(_ data: Data, needle: Data) -> Bool {
        guard !needle.isEmpty, data.count >= needle.count else {
            return false
        }
        var search = data.startIndex
        while let range = data.range(of: needle, in: search ..< data.endIndex) {
            let startsToken = range.lowerBound == data.startIndex
                || !isReferenceNameByte(data[data.index(before: range.lowerBound)])
            let endsToken = range.upperBound == data.endIndex
                || !isReferenceNameByte(data[range.upperBound])
            if startsToken && endsToken {
                return true
            }
            search = range.upperBound
        }
        return false
    }

    fileprivate func isReferenceNameByte(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
            || (byte >= 0x30 && byte <= 0x39)
            || byte == 0x5F
            || byte == 0x2E
    }

    fileprivate func requireInjectableHost(_ target: URL) throws {
        if try isProtectedMachO(target) {
            throw Error.generic(String(
                format: NSLocalizedString("The selected host “%@” is encrypted and cannot be used.", comment: ""),
                target.lastPathComponent
            ))
        }
    }

    func locateLiteFamilyHost() throws -> URL {
        if let host = locateFrameworkMainHost(named: "ProtobufLite3") {
            DDLogInfo("Lite-family host resolved to ProtobufLite3: \(host.path)", ddlog: logger)
            return host
        }

        if let host = locateFrameworkMainHost(named: "ProtobufLite") {
            DDLogInfo("Lite-family host resolved to ProtobufLite: \(host.path)", ddlog: logger)
            return host
        }

        throw Error.generic(NSLocalizedString("Unable to locate ProtobufLite.", comment: ""))
    }

    /// 只解析 `Frameworks/<name>.framework` 的主 Mach-O（CFBundleExecutable，否则同名可执行文件）。
    fileprivate func locateFrameworkMainHost(named familyName: String) -> URL? {
        let frameworkURL = bundleURL
            .appendingPathComponent("Frameworks")
            .appendingPathComponent("\(familyName).framework")
        guard checkIsBundle(frameworkURL) else {
            return nil
        }
        if let executableURL = try? locateExecutableInBundle(frameworkURL), isReadableMachO(executableURL) {
            return executableURL
        }
        let fallback = frameworkURL.appendingPathComponent(familyName)
        guard isReadableMachO(fallback) else {
            return nil
        }
        return fallback
    }

    fileprivate func isReadableMachO(_ target: URL) -> Bool {
        FileManager.default.isReadableFile(atPath: target.path) && isMachO(target)
    }

    func locateNamedHost(_ name: String) -> URL? {
        let raw = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return nil
        }

        let frameworksURL = bundleURL.appendingPathComponent("Frameworks")
        let lower = raw.lowercased()
        let withoutFrameworkExt = lower.hasSuffix(".framework") ? String(raw.dropLast(10)) : raw
        let withoutDylibExt = lower.hasSuffix(".dylib") ? String(raw.dropLast(6)) : raw

        var candidates = [URL]()
        var frameworkNames = [String]()
        for candidateName in [raw, "\(withoutFrameworkExt).framework", "\(withoutDylibExt).framework"] {
            if !frameworkNames.contains(candidateName) {
                frameworkNames.append(candidateName)
            }
        }
        for frameworkName in frameworkNames {
            let frameworkURL = frameworksURL.appendingPathComponent(frameworkName)
            if checkIsBundle(frameworkURL) {
                if let executableURL = try? locateExecutableInBundle(frameworkURL) {
                    candidates.append(executableURL)
                }
                candidates.append(frameworkURL.appendingPathComponent(withoutFrameworkExt))
                if withoutFrameworkExt != withoutDylibExt {
                    candidates.append(frameworkURL.appendingPathComponent(withoutDylibExt))
                }
            }
        }

        candidates.append(frameworksURL.appendingPathComponent(raw))
        candidates.append(frameworksURL.appendingPathComponent(withoutFrameworkExt))
        candidates.append(frameworksURL.appendingPathComponent("\(withoutDylibExt).dylib"))

        var seen = Set<String>()
        for candidate in candidates {
            let path = candidate.path
            guard seen.insert(path).inserted else {
                continue
            }
            guard isReadableMachO(candidate) else {
                continue
            }
            return candidate
        }

        return nil
    }

    static func availableDependencyHostNames(in bundleURL: URL) -> [String] {
        let frameworksURL = bundleURL.appendingPathComponent("Frameworks")
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: frameworksURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey]
        ) else {
            return []
        }

        let names = contents
            .compactMap { url -> String? in
                let name = url.lastPathComponent
                let lower = name.lowercased()
                if name.hasPrefix(".") || name.hasSuffix(".\(alternateSuffix)") {
                    return nil
                }
                if lower.hasPrefix("libswift") || ignoredDylibAndFrameworkNames.contains(lower) {
                    return nil
                }
                if FileManager.default.fileExists(atPath: url.appendingPathComponent(".troll-fools").path) {
                    return nil
                }
                if lower.hasSuffix(".framework") || lower.hasSuffix(".dylib") {
                    return name
                }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isRegularFile == true && !name.contains(".") {
                    return name
                }
                return nil
            }

        let priority = ["ProtobufLite3.framework", "ProtobufLite2.framework", "ProtobufLite.framework"]
        return names.sorted { lhs, rhs in
            let lhsRank = priority.firstIndex(of: lhs) ?? priority.count
            let rhsRank = priority.firstIndex(of: rhs) ?? priority.count
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    static func availableDependencyHosts(in bundleURL: URL) -> [(name: String, isEncrypted: Bool)] {
        let frameworksURL = bundleURL.appendingPathComponent("Frameworks")
        let names = availableDependencyHostNames(in: bundleURL)
        var result = [(name: String, isEncrypted: Bool)]()
        result.reserveCapacity(names.count)

        for name in names {
            let candidateURL = frameworksURL.appendingPathComponent(name)
            let machOURL: URL?
            if name.lowercased().hasSuffix(".framework") {
                if let execURL = try? InjectorV3.main.locateExecutableInBundle(candidateURL),
                   InjectorV3.main.isMachO(execURL)
                {
                    machOURL = execURL
                } else {
                    let fallback = candidateURL.appendingPathComponent(candidateURL.deletingPathExtension().lastPathComponent)
                    machOURL = InjectorV3.main.isMachO(fallback) ? fallback : nil
                }
            } else {
                machOURL = InjectorV3.main.isMachO(candidateURL) ? candidateURL : nil
            }

            guard let machOURL else {
                continue
            }
            let isEncrypted = (try? InjectorV3.main.isProtectedMachO(machOURL)) ?? true
            result.append((name: name, isEncrypted: isEncrypted))
        }

        return result
    }

    fileprivate static func findResource(_ name: String, fileExtension: String) -> URL {
        if let url = Bundle.main.url(forResource: name, withExtension: fileExtension) {
            return url
        }
        if let firstArg = ProcessInfo.processInfo.arguments.first {
            let execURL = URL(fileURLWithPath: firstArg)
                .deletingLastPathComponent()
                .appendingPathComponent(name)
                .appendingPathExtension(fileExtension)
            if FileManager.default.isReadableFile(atPath: execURL.path) {
                return execURL
            }
        }
        if let tfProxy = LSApplicationProxy(forIdentifier: Constants.gAppIdentifier),
           let tfBundleURL = tfProxy.bundleURL()
        {
            let execURL = tfBundleURL
                .appendingPathComponent(name)
                .appendingPathExtension(fileExtension)
            if FileManager.default.isReadableFile(atPath: execURL.path) {
                return execURL
            }
        }
        fatalError("Unable to locate resource \(name)")
    }
}
