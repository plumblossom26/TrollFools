//
//  InjectorV3+Command.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/9.
//

import CocoaLumberjackSwift
import Foundation
import MachOKit

extension InjectorV3 {
    // MARK: - chown

    fileprivate static let chownBinaryURL = findExecutable("chown")

    func cmdChangeOwner(_ target: URL, owner: uid_t, groupOwner: uid_t? = nil, recursively: Bool = false) throws {
        if isPrivileged {
            try Self.rootChangeOwner(target, owner: owner, groupOwner: groupOwner, recursively: recursively)
            return
        }
        try Self.spawnChangeOwner(target, owner: owner, groupOwner: groupOwner, recursively: recursively, ddlog: logger)
    }

    static func privilegedChangeOwner(_ target: URL, owner: uid_t, groupOwner: uid_t? = nil, recursively: Bool = false) throws {
        if geteuid() == 0 {
            try rootChangeOwner(target, owner: owner, groupOwner: groupOwner, recursively: recursively)
            return
        }
        try spawnChangeOwner(target, owner: owner, groupOwner: groupOwner, recursively: recursively, ddlog: .sharedInstance)
    }

    private static func spawnChangeOwner(
        _ target: URL,
        owner: uid_t,
        groupOwner: uid_t? = nil,
        recursively: Bool = false,
        ddlog: DDLog
    ) throws {
        var args = [String]()
        if recursively {
            args.append("-R")
        }
        if let groupOwner {
            args.append(String(format: "%d:%d", owner, groupOwner))
        } else {
            args.append(String(format: "%d", owner))
        }
        args.append(target.path)
        let receipt = try Execute.rootSpawnWithOutputs(binary: chownBinaryURL.path, arguments: args, ddlog: ddlog)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try Execute.throwCommandFailure("chown", receipt: receipt)
        }
    }

    func cmdChangeOwnerToInstalld(_ target: URL, recursively: Bool = false) throws {
        try cmdChangeOwner(target, owner: 33, groupOwner: 33, recursively: recursively)
    }

    private static func rootChangeOwner(_ target: URL, owner: uid_t, groupOwner: uid_t? = nil, recursively: Bool = false) throws {
        let gid: gid_t = groupOwner.map { gid_t($0) } ?? gid_t(bitPattern: -1)

        func chownSingle(_ url: URL) throws {
            let ret = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else {
                    errno = EINVAL
                    return -1
                }
                return lchown(path, owner, gid)
            }
            guard ret == 0 else {
                throw POSIXError(POSIXError.Code(rawValue: errno) ?? .EPERM)
            }
        }

        try chownSingle(target)
        guard recursively else {
            return
        }

        if let enumerator = FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil) {
            for case let fileURL as URL in enumerator {
                try chownSingle(fileURL)
            }
        }
    }

    // MARK: - cp

    fileprivate static let cpBinaryURL: URL = {
        if #available(iOS 16, *) {
            findExecutable("cp")
        } else {
            findExecutable("cp-15")
        }
    }()

    func cmdCopy(from srcURL: URL, to destURL: URL, clone: Bool = false, overwrite: Bool = false) throws {
        if isPrivileged {
            try rootCopy(from: srcURL, to: destURL, overwrite: overwrite)
            return
        }
        if overwrite {
            try? cmdRemove(destURL, recursively: true)
        }
        var args = [String]()
        if clone {
            args.append("--reflink=auto")
        }
        args += ["-rfp", srcURL.path, destURL.path]
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.cpBinaryURL.path, arguments: args, ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("cp", receipt: receipt)
        }
    }

    private func rootCopy(from srcURL: URL, to destURL: URL, overwrite: Bool = false) throws {
        if overwrite {
            try? Self.rootRemove(destURL, recursively: true)
        }
        try FileManager.default.copyItem(at: srcURL, to: destURL)
    }

    // MARK: - ldid

    fileprivate static let ldidBinaryURL: URL = findExecutable("ldid")

    func cmdPseudoSign(_ target: URL, force: Bool = false) throws {
        var hasCodeSign = false
        var preservesEntitlements = false

        func sliceHasCodeSign(_ machOFile: MachOFile) -> Bool {
            for command in machOFile.loadCommands {
                if case .codeSignature = command {
                    return true
                }
            }
            return false
        }

        let targetFile = try MachOKit.loadFromFile(url: target)
        switch targetFile {
        case let .machO(machOFile):
            preservesEntitlements = machOFile.header.fileType == .execute
            hasCodeSign = sliceHasCodeSign(machOFile)
        case let .fat(fatFile):
            let machOFiles = try fatFile.machOFiles()
            hasCodeSign = !machOFiles.isEmpty && machOFiles.allSatisfy(sliceHasCodeSign)
            preservesEntitlements = machOFiles.contains { $0.header.fileType == .execute }
        }

        guard force || !hasCodeSign else {
            return
        }

        if preservesEntitlements && hasCodeSign {
            let entReceipt = try Execute.rootSpawnWithOutputs(binary: Self.ldidBinaryURL.path, arguments: [
                "-e", target.path,
            ], ddlog: logger)

            guard entReceipt.error == nil,
                  case let .exit(code) = entReceipt.terminationReason,
                  code == EXIT_SUCCESS
            else {
                try throwCommandFailure("ldid", receipt: entReceipt)
            }

            let xmlContent = entReceipt.stdout
            if !xmlContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let xmlURL = temporaryDirectoryURL
                    .appendingPathComponent("\(UUID().uuidString)_\(target.lastPathComponent)")
                    .appendingPathExtension("xml")
                defer {
                    try? FileManager.default.removeItem(at: xmlURL)
                }

                try xmlContent.write(to: xmlURL, atomically: true, encoding: .utf8)

                let signReceipt = try Execute.rootSpawnWithOutputs(binary: Self.ldidBinaryURL.path, arguments: [
                    "-S\(xmlURL.path)", target.path,
                ], ddlog: logger)

                guard signReceipt.error == nil,
                      case let .exit(signCode) = signReceipt.terminationReason,
                      signCode == EXIT_SUCCESS
                else {
                    try throwCommandFailure("ldid", receipt: signReceipt)
                }
                return
            }
        }

        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.ldidBinaryURL.path, arguments: [
            "-S", target.path,
        ], ddlog: logger)

        guard receipt.error == nil,
              case let .exit(code) = receipt.terminationReason,
              code == EXIT_SUCCESS
        else {
            try throwCommandFailure("ldid", receipt: receipt)
        }
    }

    // MARK: - mkdir

    fileprivate static let mkdirBinaryURL = findExecutable("mkdir")

    func cmdMakeDirectory(at target: URL, withIntermediateDirectories: Bool = false) throws {
        if isPrivileged {
            try Self.rootMakeDirectory(at: target, withIntermediateDirectories: withIntermediateDirectories)
            return
        }
        try Self.spawnMakeDirectory(at: target, withIntermediateDirectories: withIntermediateDirectories, ddlog: logger)
    }

    static func privilegedMakeDirectory(at target: URL, withIntermediateDirectories: Bool = false) throws {
        if geteuid() == 0 {
            try rootMakeDirectory(at: target, withIntermediateDirectories: withIntermediateDirectories)
            return
        }
        try spawnMakeDirectory(at: target, withIntermediateDirectories: withIntermediateDirectories, ddlog: .sharedInstance)
    }

    private static func spawnMakeDirectory(
        at target: URL,
        withIntermediateDirectories: Bool = false,
        ddlog: DDLog
    ) throws {
        var args = [String]()
        if withIntermediateDirectories {
            args.append("-p")
        }
        args.append(target.path)
        let receipt = try Execute.rootSpawnWithOutputs(binary: mkdirBinaryURL.path, arguments: args, ddlog: ddlog)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try Execute.throwCommandFailure("mkdir", receipt: receipt)
        }
    }

    private static func rootMakeDirectory(at target: URL, withIntermediateDirectories: Bool = false) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: withIntermediateDirectories)
    }

    // MARK: - mv

    fileprivate static let mvBinaryURL: URL = {
        if #available(iOS 16, *) {
            findExecutable("mv")
        } else {
            findExecutable("mv-15")
        }
    }()

    func cmdMove(from srcURL: URL, to destURL: URL, overwrite: Bool = false) throws {
        if isPrivileged {
            try rootMove(from: srcURL, to: destURL, overwrite: overwrite)
            return
        }
        if overwrite && checkIsDirectory(destURL) {
            try? cmdRemove(destURL, recursively: true)
        }
        var args = [String]()
        if overwrite {
            args.append("-f")
        }
        args += [srcURL.path, destURL.path]
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.mvBinaryURL.path, arguments: args, ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("mv", receipt: receipt)
        }
    }

    private func rootMove(from srcURL: URL, to destURL: URL, overwrite: Bool = false) throws {
        if overwrite {
            if !checkIsDirectory(destURL) {
                let ret = srcURL.withUnsafeFileSystemRepresentation { srcPath -> Int32 in
                    destURL.withUnsafeFileSystemRepresentation { destPath -> Int32 in
                        guard let srcPath, let destPath else {
                            errno = EINVAL
                            return -1
                        }
                        return rename(srcPath, destPath)
                    }
                }
                if ret == 0 {
                    return
                }
                if errno != EXDEV {
                    throw POSIXError(POSIXError.Code(rawValue: errno) ?? .EPERM)
                }
            }
            try? Self.rootRemove(destURL, recursively: true)
        }
        try FileManager.default.moveItem(at: srcURL, to: destURL)
    }

    // MARK: - rm

    fileprivate static let rmBinaryURL = findExecutable("rm")

    func cmdRemove(_ target: URL, recursively: Bool = false) throws {
        if isPrivileged {
            try Self.rootRemove(target, recursively: recursively)
            return
        }
        try Self.spawnRemove(target, recursively: recursively, ddlog: logger)
    }

    static func privilegedRemove(_ target: URL, recursively: Bool = false) throws {
        if geteuid() == 0 {
            try rootRemove(target, recursively: recursively)
            return
        }
        try spawnRemove(target, recursively: recursively, ddlog: .sharedInstance)
    }

    private static func spawnRemove(_ target: URL, recursively: Bool = false, ddlog: DDLog) throws {
        let receipt = try Execute.rootSpawnWithOutputs(binary: rmBinaryURL.path, arguments: [
            recursively ? "-rf" : "-f", target.path,
        ], ddlog: ddlog)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try Execute.throwCommandFailure("rm", receipt: receipt)
        }
    }

    private static func rootRemove(_ target: URL, recursively: Bool = false) throws {
        if !recursively {
            let retCode = target.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else {
                    errno = EINVAL
                    return -1
                }
                return unlink(path)
            }
            guard retCode == 0 || errno == ENOENT else {
                throw POSIXError(POSIXError.Code(rawValue: errno) ?? .EPERM)
            }
            return
        }
        do {
            try FileManager.default.removeItem(at: target)
        } catch let error as NSError
            where (error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError)
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
        {
            return
        }
    }

    // MARK: - ct_bypass

    fileprivate static let ctBypassBinaryURL = findExecutable("ct_bypass")

    func cmdCoreTrustBypass(_ target: URL, teamID: String) throws {
        try cmdPseudoSign(target)
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.ctBypassBinaryURL.path, arguments: [
            "-r", "-i", target.path, "-t", teamID,
        ], ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("ct_bypass", receipt: receipt)
        }
    }

    // MARK: - insert_dylib

    fileprivate static let insertDylibBinaryURL = findExecutable("insert_dylib")

    func cmdInsertLoadCommandDylib(_ target: URL, name: String, weak: Bool = false) throws {
        let dylibs = try loadedDylibsOfMachO(target)
        if dylibs.contains(name) {
            return
        }
        var args = [
            name, target.path,
            "--inplace", "--overwrite", "--no-strip-codesig", "--all-yes",
        ]
        if weak {
            args.append("--weak")
        }
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.insertDylibBinaryURL.path, arguments: args, ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("insert_dylib", receipt: receipt)
        }
    }

    // MARK: - install_name_tool

    fileprivate static let installNameToolBinaryURL = findExecutable("install_name_tool")

    func cmdInsertLoadCommandRuntimePath(_ target: URL, name: String) throws {
        let rpaths = try runtimePathsOfMachO(target)
        if rpaths.contains(name) {
            return
        }
        try cmdPseudoSign(target, force: true)
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.installNameToolBinaryURL.path, arguments: [
            "-add_rpath", name, target.path,
        ], ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("install_name_tool", receipt: receipt)
        }
    }

    func cmdChangeLoadCommandDylib(_ target: URL, from srcName: String, to destName: String) throws {
        try cmdPseudoSign(target, force: true)
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.installNameToolBinaryURL.path, arguments: [
            "-change", srcName, destName, target.path,
        ], ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("install_name_tool", receipt: receipt)
        }
    }

    // MARK: - optool

    fileprivate static let optoolBinaryURL = findExecutable("optool")

    func cmdRemoveLoadCommandDylib(_ target: URL, name: String) throws {
        let dylibs = try loadedDylibsOfMachO(target)
        guard dylibs.contains(name) else {
            return
        }
        let receipt = try Execute.rootSpawnWithOutputs(binary: Self.optoolBinaryURL.path, arguments: [
            "uninstall", "-p", name, "-t", target.path,
        ], ddlog: logger)
        guard receipt.error == nil, case let .exit(code) = receipt.terminationReason, code == EXIT_SUCCESS else {
            try throwCommandFailure("optool", receipt: receipt)
        }
    }

    // MARK: - Error Handling

    fileprivate func throwCommandFailure(_ command: String, receipt: AuxiliaryExecute.ExecuteReceipt) throws -> Never {
        try Execute.throwCommandFailure(command, receipt: receipt)
    }

    // MARK: - Path Finder

    fileprivate static func findExecutable(_ name: String) -> URL {
        if let url = Bundle.main.url(forResource: name, withExtension: nil) {
            return url
        }
        if let firstArg = ProcessInfo.processInfo.arguments.first {
            let execURL = URL(fileURLWithPath: firstArg)
                .deletingLastPathComponent().appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: execURL.path) {
                return execURL
            }
        }
        if let tfProxy = LSApplicationProxy(forIdentifier: Constants.gAppIdentifier),
           let tfBundleURL = tfProxy.bundleURL()
        {
            let execURL = tfBundleURL.appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: execURL.path) {
                return execURL
            }
        }
        fatalError("Unable to locate executable \(name)")
    }
}
