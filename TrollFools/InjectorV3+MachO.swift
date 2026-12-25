//
//  InjectorV3+MachO.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/10.
//

import Foundation
import MachOKit
import OrderedCollections

extension InjectorV3 {
    private static let machOMagicValues: Set<UInt32> = [
        0xfeedface, 0xcefaedfe,
        0xfeedfacf, 0xcffaedfe,
        0xcafebabe, 0xbebafeca,
        0xcafebabf, 0xbfbafeca,
    ]

    func isMachO(_ target: URL) -> Bool {
        let resolvedURL = target.resolvingSymlinksInPath()
        guard let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize >= 8
        else {
            return false
        }

        guard let handle = try? FileHandle(forReadingFrom: resolvedURL) else {
            return false
        }
        defer {
            try? handle.close()
        }

        guard let header = try? handle.read(upToCount: 4),
              header.count == 4
        else {
            return false
        }

        let bytes = [UInt8](header)
        let magic = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        guard Self.machOMagicValues.contains(magic) else {
            return false
        }

        return (try? MachOKit.loadFromFile(url: resolvedURL)) != nil
    }

    private func isEncryptedMachOFile(_ machOFile: MachOFile) -> Bool {
        for command in machOFile.loadCommands {
            switch command {
            case let .encryptionInfo(encryptionInfoCommand):
                if encryptionInfoCommand.cryptid != 0 {
                    return true
                }
            case let .encryptionInfo64(encryptionInfoCommand):
                if encryptionInfoCommand.cryptid != 0 {
                    return true
                }
            default:
                continue
            }
        }
        return false
    }

    func isProtectedMachO(_ target: URL) throws -> Bool {
        let machOFile = try MachOKit.loadFromFile(url: target)
        switch machOFile {
        case let .machO(machOFile):
            return isEncryptedMachOFile(machOFile)
        case let .fat(fatFile):
            let machOFiles = try fatFile.machOFiles()
            return machOFiles.contains(where: isEncryptedMachOFile)
        }
    }

    func linkedDylibsRecursivelyOfMachO(_ target: URL, collected: OrderedSet<URL> = []) throws -> OrderedSet<URL> {
        let canonicalTarget = target.resolvingSymlinksInPath().standardizedFileURL
        if collected.contains(canonicalTarget) {
            return collected
        }
        guard isMachO(canonicalTarget) else {
            return collected
        }

        var newCollected = collected
        newCollected.append(canonicalTarget)

        // If the Mach-O has a backup (made before injection), read load commands
        // from the original to avoid picking up previously-injected dylibs.
        let readTarget = hasAlternate(canonicalTarget) ? Self.alternateURL(for: canonicalTarget) : canonicalTarget
        guard isMachO(readTarget) else {
            return newCollected
        }

        let loadedDylibs = try loadedDylibsOfMachO(readTarget)
            .compactMap { resolveLoadCommand($0, loaderURL: canonicalTarget) }
        for dylib in loadedDylibs {
            guard isMachO(dylib) else {
                continue
            }
            newCollected = try linkedDylibsRecursivelyOfMachO(dylib, collected: newCollected)
        }

        return newCollected
    }

    func loadedDylibsOfMachO(_ target: URL) throws -> OrderedSet<String> {
        var dylibs = OrderedSet<String>()

        func collect(from machOFile: MachOFile) {
            for command in machOFile.loadCommands {
                switch command {
                case let .loadDylib(loadDylibCommand):
                    dylibs.append(loadDylibCommand.dylib(in: machOFile).name)
                case let .loadWeakDylib(loadWeakDylibCommand):
                    dylibs.append(loadWeakDylibCommand.dylib(in: machOFile).name)
                case let .reexportDylib(reexportDylibCommand):
                    dylibs.append(reexportDylibCommand.dylib(in: machOFile).name)
                case let .lazyLoadDylib(lazyLoadDylibCommand):
                    dylibs.append(lazyLoadDylibCommand.dylib(in: machOFile).name)
                case let .loadUpwardDylib(loadUpwardDylibCommand):
                    dylibs.append(loadUpwardDylibCommand.dylib(in: machOFile).name)
                default:
                    continue
                }
            }
        }

        let machOFile = try MachOKit.loadFromFile(url: target)
        switch machOFile {
        case let .machO(machOFile):
            collect(from: machOFile)
        case let .fat(fatFile):
            let machOFiles = try fatFile.machOFiles()
            for machOFile in machOFiles {
                collect(from: machOFile)
            }
        }
        return dylibs
    }

    func runtimePathsOfMachO(_ target: URL) throws -> OrderedSet<String> {
        var paths = OrderedSet<String>()
        let machOFile = try MachOKit.loadFromFile(url: target)
        switch machOFile {
        case let .machO(machOFile):
            for command in machOFile.loadCommands {
                switch command {
                case let .rpath(rpathCommand):
                    paths.append(rpathCommand.path(in: machOFile))
                default:
                    continue
                }
            }
        case let .fat(fatFile):
            let machOFiles = try fatFile.machOFiles()
            for machOFile in machOFiles {
                for command in machOFile.loadCommands {
                    switch command {
                    case let .rpath(rpathCommand):
                        paths.append(rpathCommand.path(in: machOFile))
                    default:
                        continue
                    }
                }
            }
        }
        return paths
    }

    func teamIdentifierOfMachO(_ target: URL) throws -> String? {
        let machOFile = try MachOKit.loadFromFile(url: target)
        switch machOFile {
        case let .machO(machOFile):
            if let codeSign = machOFile.codeSign, let teamID = codeSign.codeDirectory?.teamId(in: codeSign) {
                return teamID
            }
        case let .fat(fatFile):
            let machOFiles = try fatFile.machOFiles()
            for machOFile in machOFiles {
                if let codeSign = machOFile.codeSign, let teamID = codeSign.codeDirectory?.teamId(in: codeSign) {
                    return teamID
                }
            }
        }
        return nil
    }

    /// Unencrypted cstring and symbol-table bytes. Empty when the file is encrypted or unreadable.
    func codeSearchBlobs(of url: URL) -> [Data] {
        guard let loaded = try? MachOKit.loadFromFile(url: url) else {
            return []
        }

        var blobs: [Data] = []
        func collect(_ file: MachOFile) {
            if let data = file.cStrings?.data, !data.isEmpty {
                blobs.append(data)
            }
            if let data = file.symbolStrings?.data, !data.isEmpty {
                blobs.append(data)
            }
        }

        switch loaded {
        case let .machO(file):
            guard !isEncryptedMachOFile(file) else {
                return []
            }
            collect(file)
        case let .fat(fat):
            guard let files = try? fat.machOFiles(),
                  !files.contains(where: isEncryptedMachOFile)
            else {
                return []
            }
            for file in files {
                collect(file)
            }
        }

        // A Mach-O with neither table is unusual. Read the whole file only while it
        // is small enough that a mapped search cannot pull a game binary into memory.
        if blobs.isEmpty {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0, size <= 2_000_000, let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty {
                return [data]
            }
        }
        return blobs
    }

    fileprivate func resolveLoadCommand(_ name: String, loaderURL: URL) -> URL? {
        guard (name.hasPrefix("@rpath/") && !name.hasPrefix("@rpath/libswift"))
            || name.hasPrefix("@executable_path/")
            || name.hasPrefix("@loader_path/")
        else {
            return nil
        }

        let resolvedName: String
        if name.hasPrefix("@executable_path/") {
            resolvedName = executableURL.deletingLastPathComponent().path + "/" + String(name.dropFirst("@executable_path/".count))
        } else if name.hasPrefix("@loader_path/") {
            resolvedName = loaderURL.deletingLastPathComponent().path + "/" + String(name.dropFirst("@loader_path/".count))
        } else if name.hasPrefix("@rpath/") {
            resolvedName = frameworksDirectoryURL.path + "/" + String(name.dropFirst("@rpath/".count))
        } else {
            return nil
        }

        let resolvedURL = URL(fileURLWithPath: resolvedName).resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolvedURL.path) else {
            return nil
        }

        return resolvedURL
    }
}
