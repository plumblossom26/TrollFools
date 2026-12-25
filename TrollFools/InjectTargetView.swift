//
//  InjectTargetView.swift
//  TrollFools
//
//  Created by 82Flex on 2026/8/28.
//

import SwiftUI

struct InjectEntryView: View {
    let app: App
    let urlList: [URL]

    init(_ app: App, urlList: [URL]) {
        self.app = app
        self.urlList = urlList
    }

    var body: some View {
        if InjectorV3.advancedInjectionEnabled(for: app.bid) {
            InjectTargetView(app, urlList: urlList)
        } else {
            InjectView(app, urlList: urlList)
        }
    }
}

struct InjectTargetView: View {
    private struct DependencyHost: Identifiable, Hashable {
        let name: String
        let isEncrypted: Bool
        var id: String { name }
    }

    private static let mixedSelectionTag = "__trollfools_mixed__"

    @EnvironmentObject var appList: AppListModel

    let app: App
    let urlList: [URL]

    @State private var dependencyHosts: [DependencyHost] = []
    @State private var pluginURLs: [URL] = []
    @State private var hostPreferences: [String: InjectorV3.HostPreference] = [:]
    @State private var isPreparing = true
    @State private var didPrepare = false
    @State private var prepareError: Error?
    @State private var isInjecting = false
    @State private var showEncryptedHosts = false

    @StateObject private var viewControllerHost = ViewControllerHost()

    init(_ app: App, urlList: [URL]) {
        self.app = app
        self.urlList = urlList
    }

    @ViewBuilder
    var body: some View {
        if appList.isSelectorMode {
            mainContent
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(NSLocalizedString("Cancel", comment: "")) {
                            viewControllerHost.viewController?.navigationController?
                                .dismiss(animated: true)
                        }
                    }
                }
        } else {
            mainContent
        }
    }

    private var mainContent: some View {
        Group {
            if let prepareError {
                FailureView(
                    title: NSLocalizedString("Error", comment: ""),
                    error: prepareError,
                    onRetry: {
                        didPrepare = false
                        prepareIfNeeded()
                    }
                )
            } else if isPreparing {
                preparingContent
            } else {
                pickerContent
            }
        }
        .navigationTitle(NSLocalizedString("Inject Into", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .onViewWillAppear { viewController in
            viewControllerHost.viewController = viewController
        }
        .onAppear(perform: prepareIfNeeded)
        .background(
            NavigationLink(isActive: $isInjecting) {
                if isInjecting {
                    InjectView(
                        app,
                        urlList: pluginURLs,
                        hostPreferences: hostPreferences
                    )
                }
            } label: {
                EmptyView()
            }
        )
    }

    private var preparingContent: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(NSLocalizedString("Preparing plug-ins…", comment: ""))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pickerContent: some View {
        Form {
            if selectablePlugInURLs.count > 1 {
                Section {
                    Picker(NSLocalizedString("Apply to All", comment: ""), selection: applyAllBinding) {
                        if currentUniformSelection == nil {
                            Text(NSLocalizedString("Mixed", comment: ""))
                                .tag(Self.mixedSelectionTag)
                        }
                        hostOptionLabels
                    }
                }
            }

            Section {
                ForEach(pluginURLs, id: \.path) { url in
                    pluginRow(url)
                }
            } header: {
                Text(NSLocalizedString("Plug-Ins", comment: ""))
            } footer: {
                Text(showsProHost
                    ? NSLocalizedString("Defaults to ProtobufLite. If ProtobufLite3 is present, that is selected instead. Plug-ins that do not need it stay on the main executable.", comment: "")
                    : NSLocalizedString("Plug-ins default to the standard injection strategy. Choose a specific unencrypted framework host below if needed.", comment: ""))
            }

            if !encryptedHostNames.isEmpty {
                Section {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) {
                            showEncryptedHosts.toggle()
                        }
                    } label: {
                        HStack {
                            Label(
                                NSLocalizedString("Encrypted Hosts (Unavailable)", comment: ""),
                                systemImage: "lock.fill"
                            )
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                            Spacer()

                            Text("\(encryptedHostNames.count)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)

                            Image(systemName: showEncryptedHosts ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())

                    if showEncryptedHosts {
                        ForEach(encryptedHostNames, id: \.self) { host in
                            HStack {
                                Text(host)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Label(NSLocalizedString("Encrypted", comment: ""), systemImage: "lock.fill")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            }
                        }
                    }
                } footer: {
                    Text(NSLocalizedString("Encrypted frameworks cannot be modified directly.", comment: ""))
                }
            }

            Section {
                Button {
                    InjectorV3.saveSmartHostPreferences(hostPreferences, bid: app.bid)
                    isInjecting = true
                } label: {
                    Text(NSLocalizedString("Start Injection", comment: ""))
                        .frame(maxWidth: .infinity)
                }
                .disabled(pluginURLs.isEmpty)
            }
        }
    }

    @ViewBuilder
    private var hostOptionLabels: some View {
        Text(InjectorV3.HostPreference.standard.localizedDescription)
            .tag(InjectorV3.HostPreference.standard.storageValue)
        if showsProHost {
            Text(proOptionTitle)
                .tag(InjectorV3.HostPreference.liteFamily.storageValue)
        }
        ForEach(namedHosts, id: \.self) { host in
            Text(host).tag(InjectorV3.HostPreference.named(host).storageValue)
        }
    }

    @ViewBuilder
    private func pluginRow(_ url: URL) -> some View {
        let name = url.lastPathComponent
        if Self.allowsHostSelection(url) {
            Picker(name, selection: preferenceBinding(for: name)) {
                hostOptionLabels
            }
        } else {
            HStack {
                Text(name)
                Spacer()
                Text(NSLocalizedString("App Bundle", comment: ""))
                    .foregroundColor(.secondary)
            }
        }
    }

    private var selectablePlugInURLs: [URL] {
        pluginURLs.filter(Self.allowsHostSelection)
    }

    private var injectableHostNames: [String] {
        dependencyHosts.filter { !$0.isEncrypted }.map(\.name)
    }

    private var encryptedHostNames: [String] {
        dependencyHosts.filter(\.isEncrypted).map(\.name)
    }

    private var showsProtobufLite3: Bool {
        injectableHostNames.contains("ProtobufLite3.framework")
    }

    private var showsProHost: Bool {
        showsProtobufLite3 || injectableHostNames.contains("ProtobufLite.framework")
    }

    private var proOptionTitle: String {
        showsProtobufLite3
            ? NSLocalizedString("ProtobufLite3", comment: "")
            : NSLocalizedString("ProtobufLite", comment: "")
    }

    private var namedHosts: [String] {
        injectableHostNames.filter { host in
            host != "ProtobufLite.framework" && host != "ProtobufLite3.framework"
        }
    }

    private var currentUniformSelection: String? {
        let values = Set(selectablePlugInURLs.map { (hostPreferences[$0.lastPathComponent] ?? defaultPreference).storageValue })
        return values.count == 1 ? values.first : nil
    }

    private var applyAllBinding: Binding<String> {
        Binding(
            get: { currentUniformSelection ?? Self.mixedSelectionTag },
            set: { newValue in
                guard newValue != Self.mixedSelectionTag else {
                    return
                }
                let preference = InjectorV3.HostPreference(storageValue: newValue)
                for url in selectablePlugInURLs {
                    hostPreferences[url.lastPathComponent] = preference
                }
            }
        )
    }

    private func preferenceBinding(for name: String) -> Binding<String> {
        Binding(
            get: { (hostPreferences[name] ?? defaultPreference).storageValue },
            set: { hostPreferences[name] = InjectorV3.HostPreference(storageValue: $0) }
        )
    }

    private var defaultPreference: InjectorV3.HostPreference {
        showsProHost ? .liteFamily : .standard
    }

    private func prepareIfNeeded() {
        guard !didPrepare else {
            return
        }
        didPrepare = true
        isPreparing = true
        prepareError = nil

        let appURL = app.url
        let sources = urlList
        let needsExpansion = sources.contains { url in
            let ext = url.pathExtension.lowercased()
            return ext == "deb" || ext == "zip"
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let hosts = InjectorV3.availableDependencyHosts(in: appURL)
                .map { DependencyHost(name: $0.name, isEncrypted: $0.isEncrypted) }

            let resolved: Result<[URL], Error>
            if needsExpansion {
                do {
                    let injector = try InjectorV3(appURL)
                    resolved = .success(try injector.expandPlugInPackages(sources))
                } catch {
                    resolved = .failure(error)
                }
            } else {
                resolved = .success(sources)
            }

            DispatchQueue.main.async {
                dependencyHosts = hosts
                switch resolved {
                case let .success(urls):
                    applyResolvedURLs(urls, hosts: hosts)
                case let .failure(error):
                    prepareError = error
                    isPreparing = false
                }
            }
        }
    }

    private func applyResolvedURLs(_ urls: [URL], hosts: [DependencyHost]) {
        let injectableNames = hosts.filter { !$0.isEncrypted }.map(\.name)
        let hasProHost = injectableNames.contains("ProtobufLite3.framework")
            || injectableNames.contains("ProtobufLite.framework")

        pluginURLs = urls
        hostPreferences = Self.preferences(
            for: urls,
            bid: app.bid,
            hosts: injectableNames,
            showsProHost: hasProHost
        )
        isPreparing = false
        if Self.shouldSkipPrompt(urls: urls, bid: app.bid) {
            isInjecting = true
        }
    }

    private static func shouldSkipPrompt(urls: [URL], bid: String) -> Bool {
        guard !urls.isEmpty else {
            return false
        }
        let selectable = urls.filter(allowsHostSelection)
        if selectable.isEmpty {
            return true
        }
        guard InjectorV3.smartInjectionEnabled(for: bid) else {
            return false
        }
        let memory = InjectorV3.smartHostPreferences(bid: bid)
        return selectable.allSatisfy { memory[$0.lastPathComponent] != nil }
    }

    private static func preferences(
        for urls: [URL],
        bid: String,
        hosts: [String],
        showsProHost: Bool
    ) -> [String: InjectorV3.HostPreference] {
        let memory = InjectorV3.smartHostPreferences(bid: bid)
        var initial = [String: InjectorV3.HostPreference]()
        for url in urls where allowsHostSelection(url) {
            let name = url.lastPathComponent
            if let stored = memory[name] {
                initial[name] = normalize(stored, hosts: hosts, showsProHost: showsProHost)
            } else {
                initial[name] = showsProHost ? .liteFamily : .standard
            }
        }
        return initial
    }

    private static func normalize(
        _ preference: InjectorV3.HostPreference,
        hosts: [String],
        showsProHost: Bool
    ) -> InjectorV3.HostPreference {
        let pro: InjectorV3.HostPreference = showsProHost ? .liteFamily : .standard
        switch preference {
        case .liteFamily:
            return pro
        case .named(let host) where host == "ProtobufLite.framework" || host == "ProtobufLite3.framework":
            return pro
        case .named(let host) where !hosts.contains(host):
            return pro
        case .standard:
            return .standard
        case let other:
            return other
        }
    }

    private static func allowsHostSelection(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "dylib", "framework":
            return true
        default:
            return false
        }
    }
}
