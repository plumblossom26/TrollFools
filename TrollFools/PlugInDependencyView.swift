//
//  PlugInDependencyView.swift
//  TrollFools
//

import SwiftUI
import UIKit

struct PlugInDependencyView: View {
    let app: App
    let plugIn: InjectedPlugIn

    @State private var report: PlugInDependencyReport?
    @State private var recordedTargetTitle: String?
    @State private var didStart = false
    @State private var expandedSystemSectionIDs: Set<String> = []
    @State private var showCopiedToast = false
    @State private var toastHideWorkItem: DispatchWorkItem?

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let report {
                    reportList(report)
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(NSLocalizedString("Loading dependencies…", comment: ""))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            if showCopiedToast {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(NSLocalizedString("Copied", comment: ""))
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(Color(.secondarySystemBackground))
                        .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 4)
                )
                .padding(.bottom, 20)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .allowsHitTesting(false)
            }
        }
        .navigationTitle(plugIn.url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if let report {
                        copyToPasteboard(formattedReport(report))
                    }
                } label: {
                    Label(NSLocalizedString("Copy Report", comment: ""), systemImage: "doc.on.doc")
                }
                .disabled(report == nil)
            }
        }
        .onAppear(perform: loadIfNeeded)
    }

    private func reportList(_ report: PlugInDependencyReport) -> some View {
        List {
            Section {
                infoRow(NSLocalizedString("Plug-In Type", comment: ""), typeTitle(report.kind))
                infoRow(
                    NSLocalizedString("Plug-In Status", comment: ""),
                    report.isEnabled
                        ? NSLocalizedString("Enabled", comment: "")
                        : NSLocalizedString("Disabled", comment: "")
                )
                infoRow(NSLocalizedString("Injection Method", comment: ""), methodTitle(report.method))
                infoRow(
                    NSLocalizedString("Recorded Target", comment: ""),
                    recordedTargetTitle ?? NSLocalizedString("Not Recorded", comment: "")
                )
                if report.binaries.count == 1, let installName = report.binaries.first?.installName {
                    infoRow(NSLocalizedString("Install Name", comment: ""), installName)
                }
                infoRow(NSLocalizedString("Path", comment: ""), report.path)
            } footer: {
                paddedFooter(NSLocalizedString("The recorded target is where TrollFools inserts this plug-in the next time it is enabled.", comment: ""))
            }

            Section {
                if report.hosts.isEmpty {
                    Text(emptyHostMessage(report))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(report.hosts) { host in
                        Button {
                            copyToPasteboard("\(host.title)\n\(host.loadPath)")
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(host.title)
                                    .font(.body)
                                    .foregroundColor(.primary)
                                Text(hostDetail(host))
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                Text(host.loadPath)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            } header: {
                paddedHeader(NSLocalizedString("Loaded By", comment: ""))
            }

            if report.binaries.count <= 1 {
                let libraries = report.binaries.first?.libraries ?? []
                librarySection(
                    sectionID: "__single__",
                    title: String(format: NSLocalizedString("Linked Libraries (%d)", comment: ""), libraries.count),
                    libraries: libraries
                )
            } else {
                ForEach(report.binaries) { binary in
                    librarySection(
                        sectionID: binary.id,
                        title: "\(binary.title) (\(binary.libraries.count))",
                        libraries: binary.libraries,
                        installName: binary.installName
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func librarySection(
        sectionID: String,
        title: String,
        libraries: [PlugInDependencyReport.Library],
        installName: String? = nil
    ) -> some View {
        let appLibraries = libraries.filter { !Self.isSystemLibrary($0.path) }
        let systemLibraries = libraries.filter { Self.isSystemLibrary($0.path) }
        let isSystemExpanded = expandedSystemSectionIDs.contains(sectionID)

        Section {
            if libraries.isEmpty {
                Text(NSLocalizedString("No linked libraries.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                if appLibraries.isEmpty && !isSystemExpanded {
                    Text(NSLocalizedString("No app or plug-in libraries.", comment: ""))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(appLibraries) { library in
                        libraryRow(library, isSystem: false)
                    }
                }

                if !systemLibraries.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            if isSystemExpanded {
                                expandedSystemSectionIDs.remove(sectionID)
                            } else {
                                expandedSystemSectionIDs.insert(sectionID)
                            }
                        }
                    } label: {
                        HStack {
                            Text(
                                isSystemExpanded
                                    ? String(format: NSLocalizedString("Hide System Libraries (%d)", comment: ""), systemLibraries.count)
                                    : String(format: NSLocalizedString("Show System Libraries (%d)", comment: ""), systemLibraries.count)
                            )
                            .font(.subheadline)
                            Spacer()
                            Image(systemName: isSystemExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundColor(.accentColor)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    if isSystemExpanded {
                        ForEach(systemLibraries) { library in
                            libraryRow(library, isSystem: true)
                        }
                    }
                }
            }
        } header: {
            paddedHeader(title)
        } footer: {
            if let installName {
                paddedFooter(String(format: NSLocalizedString("Install Name: %@", comment: ""), installName))
            }
        }
    }

    private func libraryRow(_ library: PlugInDependencyReport.Library, isSystem: Bool) -> some View {
        Button {
            copyToPasteboard(library.path)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(library.path)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundColor(isSystem ? .secondary : .primary)
                if library.kind != .required {
                    Text(library.kind.localizedTitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        Button {
            copyToPasteboard(value)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                selectableText(value)
                    .font(.body)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    @ViewBuilder
    private func selectableText(_ value: String) -> some View {
        if #available(iOS 15, *) {
            Text(value)
                .textSelection(.enabled)
        } else {
            Text(value)
        }
    }

    @ViewBuilder
    private func paddedHeader(_ content: String) -> some View {
        if #available(iOS 15, *) {
            Text(content)
        } else {
            Text(content)
                .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func paddedFooter(_ content: String) -> some View {
        if #available(iOS 15, *) {
            Text(content)
                .font(.footnote)
        } else {
            Text(content)
                .font(.footnote)
                .padding(.horizontal, 16)
        }
    }

    private func typeTitle(_ kind: PlugInDependencyReport.PlugInKind) -> String {
        switch kind {
        case .dylib:
            return NSLocalizedString("Dynamic Library", comment: "")
        case .framework:
            return NSLocalizedString("Framework", comment: "")
        case .bundle:
            return NSLocalizedString("Plug-In Bundle", comment: "")
        case .other:
            let ext = plugIn.url.pathExtension
            return ext.isEmpty ? NSLocalizedString("Unknown", comment: "") : ext
        }
    }

    private func methodTitle(_ method: PlugInDependencyReport.Method) -> String {
        switch method {
        case .loadCommand:
            return NSLocalizedString("Load Command", comment: "")
        case .bundleCopy:
            return NSLocalizedString("Copied Into App", comment: "")
        }
    }

    private func emptyHostMessage(_ report: PlugInDependencyReport) -> String {
        if !report.isEnabled {
            return NSLocalizedString("This plug-in is disabled, so the app is not loading it.", comment: "")
        }
        if report.method == .bundleCopy {
            return NSLocalizedString("Bundles are copied into the app and are not inserted with a load command.", comment: "")
        }
        return NSLocalizedString("No executable in this app references this plug-in.", comment: "")
    }

    private func hostDetail(_ host: PlugInDependencyReport.Host) -> String {
        let source = host.wasInjected
            ? NSLocalizedString("Inserted by TrollFools", comment: "")
            : NSLocalizedString("Already Linked", comment: "")
        if host.kind == .required {
            return source
        }
        return source + " · " + host.kind.localizedTitle
    }

    private static func isSystemLibrary(_ path: String) -> Bool {
        path.hasPrefix("/System/") || path.hasPrefix("/usr/lib/")
    }

    private func formattedReport(_ report: PlugInDependencyReport) -> String {
        var lines = [String]()
        lines.append("Plug-In: \(plugIn.url.lastPathComponent)")
        lines.append("App: \(app.name) (\(app.bid))")
        lines.append("Type: \(typeTitle(report.kind))")
        lines.append("Status: \(report.isEnabled ? "Enabled" : "Disabled")")
        lines.append("Method: \(methodTitle(report.method))")
        lines.append("Recorded Target: \(recordedTargetTitle ?? NSLocalizedString("Not Recorded", comment: ""))")
        if report.binaries.count == 1, let installName = report.binaries.first?.installName {
            lines.append("Install Name: \(installName)")
        }
        lines.append("Path: \(report.path)")

        lines.append("")
        lines.append("Loaded By (\(report.hosts.count)):")
        if report.hosts.isEmpty {
            lines.append("  \(emptyHostMessage(report))")
        } else {
            for host in report.hosts {
                lines.append("  - \(host.title) [\(hostDetail(host))] -> \(host.loadPath)")
            }
        }

        for binary in report.binaries {
            lines.append("")
            lines.append("Binary: \(binary.title) (\(binary.libraries.count) libraries)")
            if let installName = binary.installName {
                lines.append("  Install Name: \(installName)")
            }
            for library in binary.libraries {
                let suffix = library.kind == .required ? "" : " [\(library.kind.localizedTitle)]"
                lines.append("  - \(library.path)\(suffix)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.easeOut(duration: 0.18)) {
            showCopiedToast = true
        }
        toastHideWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.25)) {
                showCopiedToast = false
            }
        }
        toastHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: workItem)
    }

    private func loadIfNeeded() {
        guard !didStart else {
            return
        }
        didStart = true

        let bundleURL = app.url
        let bid = app.bid
        let plugIn = plugIn
        DispatchQueue.global(qos: .userInitiated).async {
            let built = InjectorV3.plugInDependencyReport(bundleURL: bundleURL, bid: bid, plugIn: plugIn)
            let targetTitle = built.recordedPreference?.displayName(in: bundleURL)
                ?? NSLocalizedString("Not Recorded", comment: "")
            DispatchQueue.main.async {
                recordedTargetTitle = targetTitle
                report = built
            }
        }
    }
}

extension PlugInDependencyReport.LinkKind {
    var localizedTitle: String {
        switch self {
        case .required:
            return NSLocalizedString("Required", comment: "")
        case .weak:
            return NSLocalizedString("Weak Reference", comment: "")
        case .reexport:
            return NSLocalizedString("Reexport", comment: "")
        case .lazy:
            return NSLocalizedString("Lazy Load", comment: "")
        case .upward:
            return NSLocalizedString("Upward Load", comment: "")
        }
    }
}
