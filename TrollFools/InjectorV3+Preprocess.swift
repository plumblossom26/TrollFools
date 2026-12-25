//
//  InjectorV3+Preprocess.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import ArArchiveKit
import CocoaLumberjackSwift
import Foundation
import SWCompression
import ZIPFoundation

extension InjectorV3 {
    // MARK: - Constants

    fileprivate static let allowedPathExtensions: Set<String> = ["bundle", "dylib", "framework"]

    // MARK: - Shared Methods

    func preprocessAssets(
        _ assetURLs: [URL],
        hostPreferences: [String: HostPreference] = [:]
    ) throws -> (urls: [URL], hostPreferences: [String: HostPreference]) {
        DDLogVerbose("Preprocess \(assetURLs.map { $0.path })", ddlog: logger)

        let stagingRootURL = temporaryDirectoryURL
            .appendingPathComponent("Preprocess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRootURL, withIntermediateDirectories: true)

        var preparedAssetURLs = [URL]()
        var urlsToMarkAsInjected = [URL]()
        var resolvedPreferences = hostPreferences

        for (index, assetURL) in assetURLs.enumerated() {
            let lowerExt = assetURL.pathExtension.lowercased()
            let inheritedPreference = hostPreferences[assetURL.lastPathComponent] ?? .standard
            if lowerExt == "zip" || lowerExt == "deb" {
                let extractedURL = stagingRootURL
                    .appendingPathComponent("\(index)_\(UUID().uuidString)_\(assetURL.lastPathComponent)")
                    .appendingPathExtension("extracted")

                try FileManager.default.createDirectory(at: extractedURL, withIntermediateDirectories: true)
                if lowerExt == "zip" {
                    try FileManager.default.unzipItem(at: assetURL, to: extractedURL)
                } else {
                    try extractDebianPackage(at: assetURL, to: extractedURL)
                }

                let extractedItems = collectedPlugInURLs(in: extractedURL)

                for extractedItem in extractedItems {
                    if checkIsBundle(extractedItem) {
                        urlsToMarkAsInjected.append(extractedItem)
                    }
                    if resolvedPreferences[extractedItem.lastPathComponent] == nil {
                        resolvedPreferences[extractedItem.lastPathComponent] = inheritedPreference
                    }
                }

                preparedAssetURLs.append(contentsOf: extractedItems)
                continue
            } else if Self.allowedPathExtensions.contains(lowerExt) {
                let itemStagingDir = stagingRootURL.appendingPathComponent("\(index)", isDirectory: true)
                try FileManager.default.createDirectory(at: itemStagingDir, withIntermediateDirectories: true)

                let copiedURL = itemStagingDir
                    .appendingPathComponent(assetURL.lastPathComponent)
                try FileManager.default.copyItem(at: assetURL, to: copiedURL)

                if checkIsBundle(copiedURL) {
                    urlsToMarkAsInjected.append(copiedURL)
                }

                resolvedPreferences[copiedURL.lastPathComponent] = inheritedPreference
                preparedAssetURLs.append(copiedURL)
                continue
            }
        }

        try markBundlesAsInjected(urlsToMarkAsInjected, privileged: false)

        preparedAssetURLs.removeAll(where: { Self.ignoredDylibAndFrameworkNames.contains($0.lastPathComponent.lowercased()) })
        guard !preparedAssetURLs.isEmpty else {
            throw Error.generic(NSLocalizedString("No valid plug-ins found.", comment: ""))
        }

        return (preparedAssetURLs, resolvedPreferences)
    }

    /// 把 deb / zip 解开，返回里面的插件。普通 dylib / framework / bundle 原样返回。
    func expandPlugInPackages(_ assetURLs: [URL]) throws -> [URL] {
        var prepared = [URL]()

        for assetURL in assetURLs {
            let lowerExt = assetURL.pathExtension.lowercased()
            if lowerExt == "zip" || lowerExt == "deb" {
                let extractedURL = temporaryDirectoryURL
                    .appendingPathComponent("\(UUID().uuidString)_\(assetURL.lastPathComponent)")
                    .appendingPathExtension("extracted")
                try FileManager.default.createDirectory(at: extractedURL, withIntermediateDirectories: true)
                if lowerExt == "zip" {
                    try FileManager.default.unzipItem(at: assetURL, to: extractedURL)
                } else {
                    try extractDebianPackage(at: assetURL, to: extractedURL)
                }
                prepared.append(contentsOf: collectedPlugInURLs(in: extractedURL))
            } else if Self.allowedPathExtensions.contains(lowerExt) {
                prepared.append(assetURL)
            }
        }

        prepared.removeAll {
            Self.ignoredDylibAndFrameworkNames.contains($0.lastPathComponent.lowercased())
        }
        guard !prepared.isEmpty else {
            throw Error.generic(NSLocalizedString("No valid plug-ins found.", comment: ""))
        }
        return prepared
    }

    func collectedPlugInURLs(in directory: URL) -> [URL] {
        var extractedItems = [URL]()
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        while let item = enumerator.nextObject() as? URL {
            let itemExt = item.pathExtension.lowercased()
            guard Self.allowedPathExtensions.contains(itemExt) else {
                continue
            }
            extractedItems.append(item)
            if itemExt == "bundle" || itemExt == "framework" {
                enumerator.skipDescendants()
            }
        }
        return extractedItems
    }
}

fileprivate extension InjectorV3 {
    func extractDebianPackage(at debURL: URL, to targetURL: URL) throws {
        let fileHandle = try FileHandle(forReadingFrom: debURL)
        defer {
            try? fileHandle.close()
        }

        let archiveData = fileHandle.readDataToEndOfFile()
        let archiveReader = try ArArchiveReader(archive: [UInt8](archiveData))

        var contentData: Data?
        for (header, data) in archiveReader {
            if header.name == "data.tar" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = Data(data)
                break
            } else if header.name == "data.tar.gz" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try GzipArchive.unarchive(archive: Data(data))
                break
            } else if header.name == "data.tar.bz2" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try BZip2.decompress(data: Data(data))
                break
            } else if header.name == "data.tar.lzma" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try LZMA.decompress(data: Data(data))
                break
            } else if header.name == "data.tar.xz" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try XZArchive.unarchive(archive: Data(data))
                break
            } else if header.name == "data.tar.lz4" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try LZ4.decompress(data: Data(data))
                break
            } else if header.name == "data.tar.zst" {
                DDLogInfo("Extracting \(header.name)", ddlog: logger)
                contentData = try ZStd.unarchive(archive: Data(data))
                break
            } else {
                continue
            }
        }

        guard let contentData else {
            throw Error.generic(NSLocalizedString("Unable to locate the data archive in the Debian package.", comment: ""))
        }

        let tarURL = targetURL.appendingPathComponent("data.tar")
        try contentData.write(to: tarURL)
        defer {
            try? FileManager.default.removeItem(at: tarURL)
        }

        let tarHandle = try FileHandle(forReadingFrom: tarURL)
        defer {
            try? tarHandle.close()
        }

        struct ContainerEntry {
            let relativePath: String
            let info: TarEntryInfo
            let data: Data?
        }

        func normalizeTarPath(_ raw: String) -> String {
            var path = raw
            while path.hasPrefix("./") {
                path.removeFirst(2)
            }
            while path.hasSuffix("/") {
                path.removeLast()
            }
            return path
        }

        func findContainer(in normalizedPath: String) -> (prefix: String, name: String, relativePath: String, isFramework: Bool)? {
            let components = normalizedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if components.contains("__MACOSX") {
                return nil
            }
            for (index, component) in components.enumerated() {
                let lower = component.lowercased()
                let isBundle = lower.hasSuffix(".bundle") && component.count > 7
                let isFramework = lower.hasSuffix(".framework") && component.count > 10
                guard isBundle || isFramework else {
                    continue
                }
                guard !component.hasPrefix("."), component != ".." else {
                    return nil
                }
                let prefix = components[0 ... index].joined(separator: "/")
                let relativePath = (index + 1 < components.count)
                    ? components[(index + 1)...].joined(separator: "/")
                    : ""
                return (prefix: prefix, name: component, relativePath: relativePath, isFramework: isFramework)
            }
            return nil
        }

        let targetPrefix = targetURL.standardizedFileURL.path.hasSuffix("/")
            ? targetURL.standardizedFileURL.path
            : targetURL.standardizedFileURL.path + "/"

        var hasAnyInjectedBinary = false
        var tarReader = TarReader(fileHandle: tarHandle)
        var containerPrefixByName = [String: String]()
        var containerOrder = [String]()
        var containerNames = [String: String]()
        var containerContents = [String: [ContainerEntry]]()

        while let entry = try tarReader.read() {
            let normalizedName = normalizeTarPath(entry.info.name)
            guard !normalizedName.isEmpty else {
                continue
            }

            if let container = findContainer(in: normalizedName) {
                if let existingPrefix = containerPrefixByName[container.name] {
                    guard existingPrefix == container.prefix else {
                        continue
                    }
                } else {
                    containerPrefixByName[container.name] = container.prefix
                    containerOrder.append(container.prefix)
                    containerNames[container.prefix] = container.name
                    containerContents[container.prefix] = []
                    DDLogWarn("Found \(container.isFramework ? "framework" : "bundle") \(container.prefix) name \(container.name)", ddlog: logger)
                }

                if !container.relativePath.isEmpty {
                    containerContents[container.prefix]?.append(ContainerEntry(
                        relativePath: container.relativePath,
                        info: entry.info,
                        data: entry.data
                    ))
                    if container.isFramework && entry.info.type == .regular {
                        hasAnyInjectedBinary = true
                    }
                }
            } else if entry.info.type == .regular && normalizedName.lowercased().hasSuffix(".dylib") {
                guard let entryData = entry.data else {
                    continue
                }

                let dylibName = URL(fileURLWithPath: normalizedName).lastPathComponent
                guard !dylibName.isEmpty, !dylibName.hasPrefix("."), dylibName != ".." else {
                    continue
                }

                let entryURL = targetURL.appendingPathComponent(dylibName)
                guard entryURL.standardizedFileURL.path.hasPrefix(targetPrefix) else {
                    DDLogWarn("Skipping unsafe tar entry \(entry.info.name)", ddlog: logger)
                    continue
                }

                DDLogWarn("Found dylib \(entry.info.name) name \(dylibName)", ddlog: logger)

                try entryData.write(to: entryURL)
                hasAnyInjectedBinary = true
            }
        }

        if !hasAnyInjectedBinary {
            throw Error.generic(NSLocalizedString("No dylib found in the Debian package.", comment: ""))
        }

        let fileManager = FileManager.default
        for containerPrefix in containerOrder {
            guard let containerName = containerNames[containerPrefix],
                  let contents = containerContents[containerPrefix]
            else {
                continue
            }

            DDLogInfo("Preparing to copy container \(containerPrefix)", ddlog: logger)

            let destinationBundleURL = targetURL.appendingPathComponent(containerName)
            guard destinationBundleURL.standardizedFileURL.path.hasPrefix(targetPrefix) else {
                DDLogWarn("Skipping unsafe container destination \(containerName)", ddlog: logger)
                continue
            }

            if fileManager.fileExists(atPath: destinationBundleURL.path) {
                try fileManager.removeItem(at: destinationBundleURL)
            }

            try fileManager.createDirectory(at: destinationBundleURL, withIntermediateDirectories: true)

            let bundlePrefix = destinationBundleURL.standardizedFileURL.path.hasSuffix("/")
                ? destinationBundleURL.standardizedFileURL.path
                : destinationBundleURL.standardizedFileURL.path + "/"

            for entry in contents {
                let destinationPath = destinationBundleURL.appendingPathComponent(entry.relativePath)
                guard destinationPath.standardizedFileURL.path.hasPrefix(bundlePrefix) else {
                    DDLogWarn("Skipping unsafe tar entry outside container: \(entry.info.name)", ddlog: logger)
                    continue
                }

                switch entry.info.type {
                case .directory:
                    try fileManager.createDirectory(at: destinationPath, withIntermediateDirectories: true)
                case .regular:
                    try fileManager.createDirectory(at: destinationPath.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard let fileData = entry.data else {
                        DDLogWarn("Unable to read data for \(entry.info.name)", ddlog: logger)
                        continue
                    }
                    try fileData.write(to: destinationPath)
                default:
                    continue
                }
            }

            DDLogInfo("Successfully copied container \(containerName)", ddlog: logger)
        }
    }
}

fileprivate enum ZStd {
    static func unarchive(archive: Data) throws -> Data {
        try decompress(data: archive)
    }

    static func decompress(data: Data) throws -> Data {
        guard let output = TFZStdDecompressData(data) else {
            throw SWCompression.DataError.corrupted
        }
        return output
    }
}
