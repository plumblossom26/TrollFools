//
//  InjectorV3+PlugInInfo.swift
//  TrollFools
//

import Foundation
import MachOKit

struct PlugInReplacementPlan {
    let preference: InjectorV3.HostPreference
    let forcesMainExecutable: Bool
}

struct PlugInDependencyReport {
    enum PlugInKind {
        case dylib
        case framework
        case bundle
        case other
    }

    enum Method {
        case loadCommand
        case bundleCopy
    }

    enum LinkKind: String {
        case required
        case weak
        case reexport
        case lazy
        case upward
    }

    struct Library: Identifiable, Hashable {
        var id: String { "\(kind.rawValue)|\(path)" }
        let path: String
        let kind: LinkKind
    }

    struct Binary: Identifiable, Hashable {
        var id: String { title }
        let title: String
        let installName: String?
        let libraries: [Library]
    }

    struct Host: Identifiable, Hashable {
        var id: String { "\(machoPath)|\(loadPath)|\(kind.rawValue)|\(wasInjected)" }
        let title: String
        let loadPath: String
        let kind: LinkKind
        let wasInjected: Bool
        let machoPath: String
    }

    let kind: PlugInKind
    let isEnabled: Bool
    let method: Method
    let recordedPreference: InjectorV3.HostPreference?
    let path: String
    let hosts: [Host]
    let binaries: [Binary]
}

extension InjectorV3 {
    static func plugInDependencyReport(bundleURL: URL, bid: String, plugIn: InjectedPlugIn) -> PlugInDependencyReport {
        let kind = plugInKind(of: plugIn.url)
        let binaryURLs = plugInBinaries(of: plugIn.url)
        let binaries = binaryURLs.map { binary -> PlugInDependencyReport.Binary in
            let info = inspectMachO(of: binary)
            return PlugInDependencyReport.Binary(
                title: relativePath(of: binary, to: plugIn.url),
                installName: info.installName,
                libraries: info.libraries.sorted(by: libraryComesFirst)
            )
        }
        let ownPaths = Set(binaryURLs.map { canonicalPath(of: $0) })
        let hosts = plugIn.isEnabled
            ? injectionHosts(bundleURL: bundleURL, plugInURL: plugIn.url, excluding: ownPaths)
            : []
        return PlugInDependencyReport(
            kind: kind,
            isEnabled: plugIn.isEnabled,
            method: kind == .bundle ? .bundleCopy : .loadCommand,
            recordedPreference: storedHostPreferences(bid: bid)[plugIn.url.lastPathComponent],
            path: plugIn.url.path,
            hosts: hosts,
            binaries: binaries
        )
    }

    /// Where a live plug-in should be inserted again so a replacement stays on the same host.
    static func replacementInjectionPlan(bundleURL: URL, plugInURL: URL) -> PlugInReplacementPlan? {
        let ownPaths = Set(plugInBinaries(of: plugInURL).map { canonicalPath(of: $0) })
        let injected = injectionHosts(bundleURL: bundleURL, plugInURL: plugInURL, excluding: ownPaths)
            .filter(\.wasInjected)
        let main = executable(in: bundleURL).map { canonicalPath(of: $0) }
        for host in injected {
            if host.machoPath == main {
                return PlugInReplacementPlan(preference: .standard, forcesMainExecutable: true)
            }
            if let name = topLevelHostName(machoPath: host.machoPath, bundleURL: bundleURL) {
                return PlugInReplacementPlan(preference: .named(name), forcesMainExecutable: false)
            }
        }
        return nil
    }

    private static func canonicalPath(of url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func plugInKind(of url: URL) -> PlugInDependencyReport.PlugInKind {
        switch url.pathExtension.lowercased() {
        case "dylib":
            return .dylib
        case "framework":
            return .framework
        case "bundle":
            return .bundle
        default:
            return .other
        }
    }

    private static func plugInBinaries(of url: URL) -> [URL] {
        let ext = url.pathExtension.lowercased()
        if ext == "dylib" {
            return FileManager.default.fileExists(atPath: url.path) ? [url] : []
        }
        if ext == "framework" {
            if let executable = executable(in: url) {
                return [executable]
            }
            return []
        }
        if ext == "bundle" {
            return binaries(inside: url)
        }
        if InjectorV3.main.isMachO(url) {
            return [url]
        }
        return []
    }

    private static func binaries(inside root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var found = [URL]()
        while let url = enumerator.nextObject() as? URL {
            let name = url.lastPathComponent
            if name.hasSuffix(".\(alternateSuffix)") {
                continue
            }
            let ext = url.pathExtension.lowercased()
            if ext == "dylib" {
                found.append(url)
            } else if ext == "framework" {
                if let executable = executable(in: url) {
                    found.append(executable)
                }
                enumerator.skipDescendants()
            } else if ext.isEmpty {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                if values?.isRegularFile == true, InjectorV3.main.isMachO(url) {
                    found.append(url)
                }
            }
        }
        return found
    }

    private static func executable(in bundle: URL) -> URL? {
        if let url = Bundle(url: bundle)?.executableURL, FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        let infoURL = bundle.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let name = plist["CFBundleExecutable"] as? String
        {
            let url = bundle.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }

        let fallback = bundle.appendingPathComponent(bundle.deletingPathExtension().lastPathComponent)
        guard FileManager.default.fileExists(atPath: fallback.path) else {
            return nil
        }
        return fallback
    }

    private static func injectionHosts(
        bundleURL: URL,
        plugInURL: URL,
        excluding ownPaths: Set<String>
    ) -> [PlugInDependencyReport.Host] {
        var hosts = [PlugInDependencyReport.Host]()
        var seen = Set<String>()
        for macho in referenceCandidates(in: bundleURL) {
            let path = canonicalPath(of: macho)
            if ownPaths.contains(path) {
                continue
            }

            let current = linkedLibraries(of: macho)
            guard !current.isEmpty else {
                continue
            }

            let backup = alternateURL(for: macho)
            let hasBackup = FileManager.default.fileExists(atPath: backup.path)
            let originalPaths: Set<String> = hasBackup
                ? Set(linkedLibraries(of: backup).map(\.path))
                : []

            for library in current where loadPath(library.path, references: plugInURL) {
                let wasInjected = hasBackup && !originalPaths.contains(library.path)
                let key = "\(path)\n\(library.path)\n\(library.kind.rawValue)\n\(wasInjected)"
                guard seen.insert(key).inserted else {
                    continue
                }
                hosts.append(PlugInDependencyReport.Host(
                    title: hostTitle(of: macho, bundleURL: bundleURL),
                    loadPath: library.path,
                    kind: library.kind,
                    wasInjected: wasInjected,
                    machoPath: path
                ))
            }
        }

        return hosts.sorted { lhs, rhs in
            if lhs.wasInjected != rhs.wasInjected {
                return lhs.wasInjected && !rhs.wasInjected
            }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private static func referenceCandidates(in bundleURL: URL) -> [URL] {
        var urls = [URL]()
        var seen = Set<String>()

        func append(_ url: URL) {
            let path = canonicalPath(of: url)
            guard seen.insert(path).inserted else {
                return
            }
            guard FileManager.default.fileExists(atPath: url.path) else {
                return
            }
            urls.append(url)
        }

        if let executable = executable(in: bundleURL) {
            append(executable)
        }

        let frameworks = bundleURL.appendingPathComponent("Frameworks")
        if let children = try? FileManager.default.contentsOfDirectory(
            at: frameworks,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for child in children {
                let ext = child.pathExtension.lowercased()
                if ext == "dylib" {
                    append(child)
                } else if ext == "framework", let executable = executable(in: child) {
                    append(executable)
                } else if ext.isEmpty {
                    let values = try? child.resourceValues(forKeys: [.isRegularFileKey])
                    if values?.isRegularFile == true, InjectorV3.main.isMachO(child) {
                        append(child)
                    }
                }
            }
        }

        let suffix = ".\(alternateSuffix)"
        if let enumerator = FileManager.default.enumerator(
            at: frameworks,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            while let url = enumerator.nextObject() as? URL {
                if enumerator.level > 4 {
                    enumerator.skipDescendants()
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                if enumerator.level == 2 && values?.isDirectory == true && url.lastPathComponent != "Versions" {
                    enumerator.skipDescendants()
                    continue
                }
                guard values?.isRegularFile == true else {
                    continue
                }
                let name = url.lastPathComponent
                guard name.hasSuffix(suffix) else {
                    continue
                }
                let originalName = String(name.dropLast(suffix.count))
                guard !originalName.isEmpty else {
                    continue
                }
                append(url.deletingLastPathComponent().appendingPathComponent(originalName))
            }
        }

        return urls
    }

    private static func topLevelHostName(machoPath: String, bundleURL: URL) -> String? {
        let normalizedMachoPath = canonicalPath(of: URL(fileURLWithPath: machoPath))
        let frameworks = canonicalPath(of: bundleURL.appendingPathComponent("Frameworks"))
        let prefix = frameworks.hasSuffix("/") ? frameworks : frameworks + "/"
        guard normalizedMachoPath.hasPrefix(prefix) else {
            return nil
        }
        let parts = normalizedMachoPath.dropFirst(prefix.count).split(separator: "/").map(String.init)
        guard let first = parts.first else {
            return nil
        }
        let lower = first.lowercased()
        if lower.hasSuffix(".dylib"), parts.count == 1 {
            return first
        }
        if lower.hasSuffix(".framework"), parts.count == 2 {
            return first
        }
        return nil
    }

    private static func hostTitle(of macho: URL, bundleURL: URL) -> String {
        if let executable = executable(in: bundleURL),
           canonicalPath(of: macho) == canonicalPath(of: executable)
        {
            return NSLocalizedString("Main Executable", comment: "")
        }
        return relativePath(of: macho, to: bundleURL)
    }

    private static func loadPath(_ loadPath: String, references plugInURL: URL) -> Bool {
        let parts = loadPath.split(separator: "/").map(String.init)
        let ext = plugInURL.pathExtension.lowercased()
        if ext == "framework" {
            return parts.contains(plugInURL.lastPathComponent)
        }
        return parts.last == plugInURL.lastPathComponent
    }

    private static func inspectMachO(of target: URL) -> (installName: String?, libraries: [PlugInDependencyReport.Library]) {
        guard let file = try? MachOKit.loadFromFile(url: target) else {
            return (nil, [])
        }

        var installName: String?
        var libraries = [PlugInDependencyReport.Library]()
        var seen = Set<String>()

        func consume<S: Sequence>(_ commands: S, _ image: MachOFile) where S.Element == LoadCommand {
            for command in commands {
                let kind: PlugInDependencyReport.LinkKind
                let name: String
                switch command {
                case let .idDylib(command):
                    if installName == nil {
                        let candidate = command.dylib(in: image).name
                        if !candidate.isEmpty {
                            installName = candidate
                        }
                    }
                    continue
                case let .loadDylib(command):
                    kind = .required
                    name = command.dylib(in: image).name
                case let .loadWeakDylib(command):
                    kind = .weak
                    name = command.dylib(in: image).name
                case let .reexportDylib(command):
                    kind = .reexport
                    name = command.dylib(in: image).name
                case let .lazyLoadDylib(command):
                    kind = .lazy
                    name = command.dylib(in: image).name
                case let .loadUpwardDylib(command):
                    kind = .upward
                    name = command.dylib(in: image).name
                default:
                    continue
                }
                guard seen.insert("\(kind.rawValue)\n\(name)").inserted else {
                    continue
                }
                libraries.append(PlugInDependencyReport.Library(path: name, kind: kind))
            }
        }

        switch file {
        case let .machO(image):
            consume(image.loadCommands, image)
        case let .fat(fat):
            guard let images = try? fat.machOFiles() else {
                return (nil, [])
            }
            for image in images {
                consume(image.loadCommands, image)
            }
        }
        return (installName, libraries)
    }

    private static func linkedLibraries(of target: URL) -> [PlugInDependencyReport.Library] {
        inspectMachO(of: target).libraries
    }

    private static func relativePath(of url: URL, to root: URL) -> String {
        let path = canonicalPath(of: url)
        let base = canonicalPath(of: root)
        if path == base {
            return url.lastPathComponent
        }
        let prefix = base.hasSuffix("/") ? base : base + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return url.lastPathComponent
    }

    private static func libraryComesFirst(
        _ lhs: PlugInDependencyReport.Library,
        _ rhs: PlugInDependencyReport.Library
    ) -> Bool {
        let lhsLocal = lhs.path.hasPrefix("@")
        let rhsLocal = rhs.path.hasPrefix("@")
        if lhsLocal != rhsLocal {
            return lhsLocal && !rhsLocal
        }
        return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
    }
}
