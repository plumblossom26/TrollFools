//
//  OptionView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import SwiftUI
import UniformTypeIdentifiers

struct OptionView: View {
    enum ActiveSheet: Identifiable {
        case settings
        case autoInject

        var id: String {
            switch self {
            case .settings: return "settings"
            case .autoInject: return "autoInject"
            }
        }
    }

    struct PendingDebWarning: Identifiable {
        let id = UUID()
        let urls: [URL]
        let stagingFolder: URL
    }

    @ObservedObject var app: App

    @EnvironmentObject var appList: AppListModel
    @Environment(\.verticalSizeClass) var verticalSizeClass

    @State var isImporterPresented = false
    @State var isImporterSelected = false
    @State private var isStagingImport = false

    @State private var pendingDebWarning: PendingDebWarning?
    @State private var activeStagingFolder: URL?

    @State var activeSheet: ActiveSheet?
    @State var importerResult: Result<[URL], any Error>?

    @State private var enabledPlugInCount: Int = 0
    @State private var disabledPlugInCount: Int = 0

    var numberOfPlugIns: Int {
        enabledPlugInCount + disabledPlugInCount
    }

    @AppStorage("isWarningHidden")
    var isWarningHidden: Bool = false

    init(_ app: App) {
        _app = ObservedObject(wrappedValue: app)
    }

    var body: some View {
        if #available(iOS 15, *) {
            wrappedContent
                .alert(
                    NSLocalizedString("Notice", comment: ""),
                    isPresented: Binding(
                        get: { pendingDebWarning != nil },
                        set: { if !$0 { pendingDebWarning = nil } }
                    ),
                    presenting: pendingDebWarning
                ) { warning in
                    Button {
                        proceedWithStagedImport(urls: warning.urls, stagingFolder: warning.stagingFolder)
                    } label: {
                        Text(NSLocalizedString("Continue", comment: ""))
                    }
                    Button(role: .destructive) {
                        isWarningHidden = true
                        proceedWithStagedImport(urls: warning.urls, stagingFolder: warning.stagingFolder)
                    } label: {
                        Text(NSLocalizedString("Continue and Don’t Show Again", comment: ""))
                    }
                    Button(role: .cancel) {
                        cleanupStagingFolder(warning.stagingFolder)
                        pendingDebWarning = nil
                    } label: {
                        Text(NSLocalizedString("Cancel", comment: ""))
                    }
                } message: { warning in
                    Text(Self.warningMessage(warning.urls))
                }
        } else {
            wrappedContent
                .alert(item: $pendingDebWarning) { warning in
                    Alert(
                        title: Text(NSLocalizedString("Notice", comment: "")),
                        message: Text(Self.warningMessage(warning.urls)),
                        primaryButton: .default(Text(NSLocalizedString("Continue", comment: ""))) {
                            proceedWithStagedImport(urls: warning.urls, stagingFolder: warning.stagingFolder)
                        },
                        secondaryButton: .cancel(Text(NSLocalizedString("Cancel", comment: ""))) {
                            cleanupStagingFolder(warning.stagingFolder)
                        }
                    )
                }
        }
    }

    var wrappedContent: some View {
        content
    }

    var content: some View {
        ZStack {
            Color(UIColor.systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 16) {
                    appSummaryHeader

                    HStack(spacing: 14) {
                        Button {
                            isImporterPresented = true
                        } label: {
                            OptionCell(option: .attach, detachCount: 0)
                        }
                        .buttonStyle(OptionCardButtonStyle())
                        .disabled(isStagingImport)
                        .accessibilityLabel(NSLocalizedString("Inject", comment: ""))

                        NavigationLink {
                            EjectListView(app)
                        } label: {
                            OptionCell(option: .detach, detachCount: numberOfPlugIns)
                        }
                        .buttonStyle(OptionCardButtonStyle())
                        .accessibilityLabel(
                            numberOfPlugIns == 0
                                ? NSLocalizedString("Manage", comment: "")
                                : String(format: NSLocalizedString("Manage %d Plug-Ins", comment: ""), numberOfPlugIns)
                        )
                    }

                    secondaryActionsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }

            if isStagingImport {
                VStack(spacing: 12) {
                    ProgressView()
                    Text(NSLocalizedString("Preparing plug-ins…", comment: ""))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(UIColor.secondarySystemGroupedBackground))
                        .shadow(color: Color.black.opacity(0.15), radius: 12, x: 0, y: 4)
                )
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .background(
            ZStack {
                Color.clear
                    .fileImporter(
                        isPresented: $isImporterPresented,
                        allowedContentTypes: Self.supportedImportTypes,
                        allowsMultipleSelection: true
                    ) { result in
                        handleImport(result)
                    }

                NavigationLink(isActive: $isImporterSelected) {
                    importerDestination
                } label: {
                    EmptyView()
                }
            }
        )
        .onAppear {
            recalculatePlugInCount()
        }
        .onChange(of: app.isInjected) { _ in
            recalculatePlugInCount()
        }
        .onChange(of: app.hasPersistedAssets) { _ in
            recalculatePlugInCount()
        }
        .onChange(of: isImporterSelected) { active in
            if !active {
                if let folder = activeStagingFolder {
                    activeStagingFolder = nil
                    cleanupStagingFolder(folder)
                }
                importerResult = nil
                recalculatePlugInCount()
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            recalculatePlugInCount()
        }) { sheet in
            switch sheet {
            case .settings:
                if #available(iOS 16, *) {
                    SettingsView(app)
                        .presentationDetents([.medium, .large])
                } else {
                    SettingsView(app)
                }
            case .autoInject:
                AutoInjectView(focusApp: app)
                    .environmentObject(appList)
            }
        }
    }

    @ViewBuilder
    private var importerDestination: some View {
        if let result = importerResult {
            switch result {
            case let .success(urls):
                InjectEntryView(
                    app,
                    urlList: urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
                )
            case let .failure(error):
                FailureView(
                    title: NSLocalizedString("Error", comment: ""),
                    error: error
                )
            }
        }
    }

    private var appSummaryHeader: some View {
        HStack(spacing: 14) {
            appIconImage(size: 56)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if let version = app.version {
                        HStack(spacing: 3) {
                            if app.isUser && app.isDetached {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundColor(.red)
                                    .accessibilityLabel(NSLocalizedString("Pinned Version", comment: ""))
                            }
                            Text(version)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(Color(UIColor.tertiarySystemFill))
                        )
                        .fixedSize()
                    }
                }

                Text(app.bid)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                plugInStatusSummary
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
        )
    }

    private var secondaryActionsCard: some View {
        VStack(spacing: 0) {
            OptionActionRow(
                icon: "arrow.up.forward.app",
                iconColor: Color(UIColor.systemBlue),
                title: NSLocalizedString("Open App", comment: ""),
                trailingIcon: "arrow.up.right"
            ) {
                AutoInjectManager.shared.openApplication(bundleID: app.bid)
            }

            Divider()
                .padding(.leading, 56)

            QuickInjectOptionRow(appBid: app.bid) {
                activeSheet = .autoInject
            }

            Divider()
                .padding(.leading, 56)

            OptionActionRow(
                icon: "gearshape.fill",
                iconColor: Color(UIColor.systemGray),
                title: NSLocalizedString("Advanced Settings", comment: ""),
                trailingIcon: "chevron.right"
            ) {
                activeSheet = .settings
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func appIconImage(size: CGFloat) -> some View {
        Image(uiImage: app.alternateIcon ?? app.icon ?? UIImage())
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    @ViewBuilder
    private var plugInStatusSummary: some View {
        HStack(spacing: 10) {
            if numberOfPlugIns == 0 {
                Text(NSLocalizedString("No Injected Plug-Ins", comment: ""))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                if enabledPlugInCount > 0 {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(UIColor.systemGreen))
                            .frame(width: 6, height: 6)
                        Text(String(format: NSLocalizedString("%d Enabled", comment: ""), enabledPlugInCount))
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                }

                if disabledPlugInCount > 0 {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color(UIColor.tertiaryLabel))
                            .frame(width: 6, height: 6)
                        Text(String(format: NSLocalizedString("%ld Turned Off", comment: ""), disabledPlugInCount))
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    static let supportedImportTypes: [UTType] = {
        var types: [UTType] = [.bundle, .framework, .package, .zip]
        if let dylib = UTType(filenameExtension: "dylib") {
            types.insert(dylib, at: 0)
        }
        if let deb = UTType(filenameExtension: "deb") {
            types.insert(deb, at: 1)
        }
        return types
    }()

    static func warningMessage(_ urls: [URL]) -> String {
        if let firstDebName = urls.first(where: { $0.pathExtension.lowercased() == "deb" })?.lastPathComponent {
            return String(
                format: NSLocalizedString("You’ve selected at least one Debian Package “%@”. We’re here to remind you that it will not work as it was in a jailbroken environment. Please make sure you know what you’re doing.", comment: ""),
                firstDebName
            )
        }
        return NSLocalizedString("You’ve selected a Debian Package. We’re here to remind you that it will not work as it was in a jailbroken environment. Please make sure you know what you’re doing.", comment: "")
    }

    private func handleImport(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            guard !urls.isEmpty else {
                return
            }
            isStagingImport = true
            DispatchQueue.global(qos: .userInitiated).async {
                AutoInjectManager.shared.captureBookmarks(for: urls)
                do {
                    let staged = try Self.stageImportedURLs(urls)
                    DispatchQueue.main.async {
                        isStagingImport = false
                        let hasDeb = staged.urls.contains { $0.pathExtension.lowercased() == "deb" }
                        if hasDeb && !isWarningHidden {
                            pendingDebWarning = PendingDebWarning(
                                urls: staged.urls,
                                stagingFolder: staged.folder
                            )
                        } else {
                            proceedWithStagedImport(
                                urls: staged.urls,
                                stagingFolder: staged.folder
                            )
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        isStagingImport = false
                        importerResult = .failure(error)
                        isImporterSelected = true
                    }
                }
            }
        case let .failure(error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            importerResult = .failure(error)
            isImporterSelected = true
        }
    }

    private func proceedWithStagedImport(urls: [URL], stagingFolder: URL) {
        if let previous = activeStagingFolder, previous != stagingFolder {
            cleanupStagingFolder(previous)
        }
        pendingDebWarning = nil
        activeStagingFolder = stagingFolder
        importerResult = .success(urls)
        isImporterSelected = true
    }

    private func cleanupStagingFolder(_ folder: URL) {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func stageImportedURLs(_ urls: [URL]) throws -> (urls: [URL], folder: URL) {
        let fileManager = FileManager.default
        let folder = InjectorV3.temporaryRoot
            .appendingPathComponent("Import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        var staged = [URL]()
        do {
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let dest = folder.appendingPathComponent(url.lastPathComponent)
                if fileManager.fileExists(atPath: dest.path) {
                    try? fileManager.removeItem(at: dest)
                }
                try fileManager.copyItem(at: url, to: dest)
                staged.append(dest)
            }
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        return (staged, folder)
    }

    private func recalculatePlugInCount() {
        let appURL = app.url
        let bid = app.bid
        DispatchQueue.global(qos: .userInitiated).async {
            let enabledURLs = InjectorV3.main.injectedAssetURLsInBundle(appURL)
            let enabledNames = Set(enabledURLs.map(\.lastPathComponent))
            let disabledCount = InjectorV3.main.persistedAssetURLs(bid: bid)
                .filter { !enabledNames.contains($0.lastPathComponent) }
                .count
            DispatchQueue.main.async {
                enabledPlugInCount = enabledURLs.count
                disabledPlugInCount = disabledCount
            }
        }
    }
}

private struct OptionCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct OptionRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed
                    ? Color(UIColor.tertiarySystemFill)
                    : Color.clear
            )
    }
}

private struct OptionActionRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    var badgeCount: Int = 0
    var trailingIcon: String = "chevron.right"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(iconColor.opacity(0.14))
                        .frame(width: 28, height: 28)

                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(iconColor)
                }

                Text(title)
                    .font(.body)
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if badgeCount > 0 {
                    Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(iconColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(iconColor.opacity(0.14))
                        )
                }

                Image(systemName: trailingIcon)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(Color(UIColor.tertiaryLabel))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(OptionRowButtonStyle())
    }
}

private struct QuickInjectOptionRow: View {
    let appBid: String
    let action: () -> Void
    @ObservedObject private var autoInjectManager = AutoInjectManager.shared

    var body: some View {
        let runnableCount = autoInjectManager
            .rules(targeting: appBid)
            .filter { $0.isEnabled && !$0.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
        OptionActionRow(
            icon: "bolt.fill",
            iconColor: Color(UIColor.systemOrange),
            title: NSLocalizedString("Quick Inject", comment: ""),
            badgeCount: runnableCount,
            trailingIcon: "chevron.right",
            action: action
        )
    }
}
