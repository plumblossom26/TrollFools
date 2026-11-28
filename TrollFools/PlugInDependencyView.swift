//
//  PlugInDependencyView.swift
//  TrollFools
//

import SwiftUI

struct PlugInDependencyView: View {
    let app: App
    let plugIn: InjectedPlugIn

    @State private var report: PlugInDependencyReport?
    @State private var didStart = false

    var body: some View {
        Group {
            if let report {
                reportList(report)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(NSLocalizedString("View Dependencies", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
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
                    recordedTargetTitle(report.recordedPreference)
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
                        VStack(alignment: .leading, spacing: 4) {
                            Text(host.title)
                                .font(.body)
                            Text(hostDetail(host))
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Text(host.loadPath)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                paddedHeader(NSLocalizedString("Loaded By", comment: ""))
            }

            if report.binaries.count <= 1 {
                librarySection(
                    title: NSLocalizedString("Linked Libraries", comment: ""),
                    libraries: report.binaries.first?.libraries ?? []
                )
            } else {
                ForEach(report.binaries) { binary in
                    librarySection(title: binary.title, libraries: binary.libraries, installName: binary.installName)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func librarySection(
        title: String,
        libraries: [PlugInDependencyReport.Library],
        installName: String? = nil
    ) -> some View {
        Section {
            if libraries.isEmpty {
                Text(NSLocalizedString("No linked libraries.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(libraries) { library in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.path)
                            .font(.body)
                        if library.kind != .required {
                            Text(library.kind.localizedTitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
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

    private func recordedTargetTitle(_ preference: InjectorV3.HostPreference?) -> String {
        guard let preference else {
            return NSLocalizedString("Not Recorded", comment: "")
        }
        return preference.displayName(in: app.url)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
            selectableText(value)
                .font(.body)
        }
        .padding(.vertical, 2)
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
            return plugIn.url.pathExtension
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
            DispatchQueue.main.async {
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
