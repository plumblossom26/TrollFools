//
//  InjectorV3+Eject.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import CocoaLumberjackSwift
import Foundation

extension InjectorV3 {
    // MARK: - Instance Methods

    func ejectAll(shouldDesist: Bool) throws {
        var assetURLs: [URL]

        assetURLs = injectedAssetURLsInBundle(bundleURL)
        if !assetURLs.isEmpty {
            try eject(assetURLs, shouldDesist: shouldDesist)
        }

        if shouldDesist {
            assetURLs = persistedAssetURLs(bid: appID)
            if !assetURLs.isEmpty {
                desist(assetURLs)
            }
        }
    }

    func eject(_ assetURLs: [URL], shouldDesist: Bool) throws {
        guard !assetURLs.isEmpty else {
            return
        }
        terminateApp()

        if !shouldDesist {
            try persistIfNecessaryOrThrow(assetURLs)
        }

        try ejectBundles(assetURLs
            .filter { $0.pathExtension.lowercased() == "bundle" })

        try ejectDylibsAndFrameworks(assetURLs
            .filter { $0.pathExtension.lowercased() == "dylib" || $0.pathExtension.lowercased() == "framework" })

        if shouldDesist {
            desist(assetURLs)
        } else {
            recordLastUsedDates(for: assetURLs)
        }
    }

    // MARK: - Private Methods

    fileprivate func ejectBundles(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        for assetURL in assetURLs {
            guard checkIsInjectedBundle(assetURL) else {
                continue
            }

            try? cmdRemove(assetURL, recursively: true)
        }
    }

    fileprivate func ejectDylibsAndFrameworks(_ assetURLs: [URL]) throws {
        guard !assetURLs.isEmpty else {
            return
        }

        let targetURLs = collectModifiedMachOs()
        guard !targetURLs.isEmpty else {
            DDLogError("Unable to find any modified Mach-Os with backup", ddlog: logger)
            throw Error.generic(NSLocalizedString("Unable to find any modified framework backup to restore.", comment: ""))
        }

        DDLogInfo("Modified Mach-Os \(targetURLs.map { $0.path })", ddlog: logger)

        let loadCommandNames = try assetURLs.map { try loadCommandNameOfAsset($0) }
        let removingSet = Set(loadCommandNames)

        for target in targetURLs {
            let backupURL = Self.alternateURL(for: target)
            if let currentDylibs = try? loadedDylibsOfMachO(target),
               let originalDylibs = try? loadedDylibsOfMachO(backupURL)
            {
                let injectedOnHost = Set(currentDylibs).subtracting(originalDylibs)
                let remainingInjected = injectedOnHost.subtracting(removingSet)

                if remainingInjected.isEmpty {
                    DDLogInfo("All injected load commands removed from \(target.lastPathComponent); restoring backup directly", ddlog: logger)
                    try restoreAlternate(target)
                    continue
                }

                let namesToRemove = loadCommandNames.filter { currentDylibs.contains($0) }
                guard !namesToRemove.isEmpty else {
                    continue
                }

                for name in namesToRemove {
                    try cmdRemoveLoadCommandDylib(target, name: name)
                }
                try cmdCoreTrustBypass(target, teamID: teamID)
                try cmdChangeOwnerToInstalld(target)
            } else {
                for name in loadCommandNames {
                    try cmdRemoveLoadCommandDylib(target, name: name)
                }
                try cmdCoreTrustBypass(target, teamID: teamID)
                try cmdChangeOwnerToInstalld(target)
            }
        }

        for assetURL in assetURLs {
            try? cmdRemove(assetURL, recursively: checkIsDirectory(assetURL))
        }

        let hasRemainingModifiedHosts = targetURLs.contains { hasAlternate($0) }
        if !hasRemainingModifiedHosts {
            let substrateFwkURL = frameworksDirectoryURL.appendingPathComponent(Self.substrateFwkName, isDirectory: true)
            try? cmdRemove(substrateFwkURL, recursively: true)
        }
    }

    fileprivate func collectModifiedMachOs() -> [URL] {
        var result = [URL]()
        var seen = Set<String>()
        let fileManager = FileManager.default
        let suffix = ".\(Self.alternateSuffix)"

        func appendIfExists(_ targetURL: URL) {
            let canonical = targetURL.resolvingSymlinksInPath().standardizedFileURL
            let resolvedTarget = hasAlternate(canonical) ? canonical : targetURL.standardizedFileURL
            guard fileManager.fileExists(atPath: resolvedTarget.path),
                  hasAlternate(resolvedTarget),
                  seen.insert(resolvedTarget.resolvingSymlinksInPath().standardizedFileURL.path).inserted
            else {
                return
            }
            result.append(resolvedTarget)
        }

        appendIfExists(executableURL)

        if let enumerator = fileManager.enumerator(
            at: frameworksDirectoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let itemURL as URL in enumerator {
                if enumerator.level > 4 {
                    enumerator.skipDescendants()
                    continue
                }

                let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                if enumerator.level == 2 && values?.isDirectory == true && itemURL.lastPathComponent != "Versions" {
                    enumerator.skipDescendants()
                    continue
                }

                guard values?.isRegularFile == true else {
                    continue
                }

                let fileName = itemURL.lastPathComponent
                guard fileName.hasSuffix(suffix) else {
                    continue
                }

                let baseName = String(fileName.dropLast(suffix.count))
                guard !baseName.isEmpty else {
                    continue
                }

                let baseURL = itemURL.deletingLastPathComponent().appendingPathComponent(baseName)
                appendIfExists(baseURL)
            }
        }

        return result
    }
}
