//
//  EjectListView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/20.
//

import CocoaLumberjackSwift
import SwiftUI
import SwiftUIIntrospect
import ZIPFoundation

struct EjectListView: View {
    @StateObject var searchViewModel = AppListSearchModel()
    @StateObject var ejectList: EjectListModel

    @State var quickLookExport: URL?
    @State var isEnablingAll = false
    @State var isDisablingAll = false
    @State var isDeletingAll = false
    @State var isExportingAll = false
    @State var isErrorOccurred = false
    @State var lastError: Error?

    @State var isReplaceImporterPresented = false
    @State var replacingPlugIn: InjectedPlugIn?
    @State var pendingReplaceURLs: [URL]?
    @State var pendingReplaceSourceURLs: [URL]?
    @State var isReplaceConfirmPresented = false
    @State var isReplaceDebWarningPresented = false
    @State var isReplacing = false
    @State var dependencyPlugIn: InjectedPlugIn?
    @State var isDependencyPresented = false

    @AppStorage("isWarningHidden")
    var isWarningHidden: Bool = false

    @State var isWarningPresented = false
    @State var isDisabledCollapsed = true

    @StateObject var viewControllerHost = ViewControllerHost()

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy

    var shouldShowActions: Bool {
        !ejectList.filter.isSearching && !ejectList.filteredPlugIns.isEmpty
    }

    var shouldDisableActions: Bool {
        isEnablingAll || isDisablingAll || isDeletingAll
    }

    init(_ app: App) {
        _ejectList = StateObject(wrappedValue: EjectListModel(app))
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
    }

    var body: some View {
        if #available(iOS 15, *) {
            content
                .alert(NSLocalizedString("Eject All", comment: ""), isPresented: $isWarningPresented) {
                    Button(role: .destructive) {
                        deleteAll(shouldDesist: true)
                    } label: {
                        Text(NSLocalizedString("Confirm", comment: ""))
                    }
                    Button(role: .cancel) {
                        isWarningPresented = false
                    } label: {
                        Text(NSLocalizedString("Cancel", comment: ""))
                    }
                } message: {
                    Text(NSLocalizedString("Are you sure you want to eject all plug-ins? This action cannot be undone.", comment: ""))
                }
                .alert(NSLocalizedString("Notice", comment: ""), isPresented: $isReplaceDebWarningPresented) {
                    Button(NSLocalizedString("Continue", comment: "")) {
                        isReplaceConfirmPresented = true
                    }
                    Button(NSLocalizedString("Continue and Don’t Show Again", comment: "")) {
                        isWarningHidden = true
                        isReplaceConfirmPresented = true
                    }
                    Button(NSLocalizedString("Cancel", comment: ""), role: .cancel) {
                        discardPendingReplace()
                    }
                } message: {
                    if let url = pendingReplaceURLs?.first {
                        Text(OptionView.warningMessage([url]))
                    }
                }
                .alert(NSLocalizedString("Replace Plug-In", comment: ""), isPresented: $isReplaceConfirmPresented) {
                    Button(NSLocalizedString("Replace Plug-In", comment: ""), role: .destructive) {
                        isReplacing = true
                    }
                    Button(NSLocalizedString("Cancel", comment: ""), role: .cancel) {
                        discardPendingReplace()
                    }
                } message: {
                    Text(replaceConfirmMessage)
                }
        } else {
            content
        }
    }

    var content: some View {
        refreshableListView
            .toolbar { toolbarContent }
            .animation(.easeOut, value: isExportingAll)
            .quickLookPreview($quickLookExport)
            .onChange(of: isReplacing) { active in
                if !active {
                    ejectList.app.reload()
                    ejectList.reload()
                }
            }
            .fileImporter(
                isPresented: $isReplaceImporterPresented,
                allowedContentTypes: [
                    .init(filenameExtension: "dylib")!,
                    .init(filenameExtension: "deb")!,
                    .bundle,
                    .framework,
                    .package,
                    .zip,
                ],
                allowsMultipleSelection: false
            ) { result in
                handleReplaceImport(result)
            }
    }

    @ViewBuilder
    var refreshableListView: some View {
        if #available(iOS 15, *) {
            searchableListView
                .refreshable {
                    ejectList.reload()
                }
        } else {
            searchableListView
                .introspect(.list, on: .iOS(.v14)) { tableView in
                    if tableView.refreshControl == nil {
                        tableView.refreshControl = {
                            let refreshControl = UIRefreshControl()
                            refreshControl.addAction(UIAction { action in
                                ejectList.reload()
                                if let control = action.sender as? UIRefreshControl {
                                    control.endRefreshing()
                                }
                            }, for: .valueChanged)
                            return refreshControl
                        }()
                    }
                }
        }
    }

    @ViewBuilder
    var searchableListView: some View {
        if #available(iOS 15, *) {
            ejectListView
                .onViewWillAppear { viewController in
                    viewControllerHost.viewController = viewController
                }
                .searchable(
                    text: $ejectList.filter.searchKeyword,
                    placement: .automatic,
                    prompt: NSLocalizedString("Search…", comment: "")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
        } else {
            ejectListView
                .onReceive(searchViewModel.$searchKeyword) {
                    ejectList.filter.searchKeyword = $0
                }
                .introspect(.viewController, on: .iOS(.v14)) { viewController in
                    viewController.navigationItem.hidesSearchBarWhenScrolling = true
                    viewControllerHost.viewController = viewController
                    if searchViewModel.searchController == nil {
                        viewController.navigationItem.searchController = {
                            let searchController = UISearchController(searchResultsController: nil)
                            searchController.searchResultsUpdater = searchViewModel
                            searchController.obscuresBackgroundDuringPresentation = false
                            searchController.hidesNavigationBarDuringPresentation = true
                            searchController.searchBar.placeholder = NSLocalizedString("Search…", comment: "")
                            return searchController
                        }()
                        searchViewModel.searchController = viewController.navigationItem.searchController
                    }
                }
        }
    }

    var ejectListView: some View {
        List {
            if enabledFilteredPlugIns.isEmpty && disabledFilteredPlugIns.isEmpty {
                Section {
                    EmptyView()
                } header: {
                    paddedHeaderFooterText(NSLocalizedString("No Injected Plug-Ins", comment: ""))
                }
            }

            if !enabledFilteredPlugIns.isEmpty {
                Section {
                    ForEach(enabledFilteredPlugIns) {
                        deletablePlugInCell($0)
                    }
                    .onDelete { deletePlugIns(enabledFilteredPlugIns, at: $0) }
                } header: {
                    paddedHeaderFooterText(NSLocalizedString("Injected Plug-Ins", comment: ""))
                }
            }

            if !disabledFilteredPlugIns.isEmpty {
                if enabledFilteredPlugIns.isEmpty {
                    Section {
                        disabledPlugInRows
                    } header: {
                        paddedHeaderFooterText(NSLocalizedString("Injected Plug-Ins", comment: ""))
                    }
                } else {
                    Section {
                        disabledPlugInRows
                    }
                }
            }

            if shouldShowActions {
                Section {
                    actionPair {
                        restoreButton
                            .disabled(shouldDisableActions || !canRestoreLastEnabled)
                            .foregroundColor((shouldDisableActions || !canRestoreLastEnabled) ? .secondary : .accentColor)
                    } trailing: {
                        shareEnabledControl
                            .foregroundColor((enabledPlugIns.isEmpty || shouldDisableActions) ? .secondary : .accentColor)
                    }
                    .plainListRow()

                    actionPair {
                        enableAllButton
                            .disabled(shouldDisableActions || !ejectList.isOkToEnableAll)
                            .foregroundColor(shouldDisableActions ? .secondary : .accentColor)
                    } trailing: {
                        disableAllButton
                            .disabled(shouldDisableActions || !ejectList.isOkToDisableAll)
                            .foregroundColor(shouldDisableActions ? .secondary : .accentColor)
                    }
                    .plainListRow()

                    deleteAllButton
                        .disabled(shouldDisableActions)
                        .foregroundColor(shouldDisableActions ? .secondary : Color(.systemRed))
                        .plainListRow()
                } footer: {
                    if ejectList.app.isFromTroll {
                        paddedHeaderFooterText(NSLocalizedString("Some plug-ins were not injected by TrollFools, please eject them with caution.", comment: ""))
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(NSLocalizedString("Plug-Ins", comment: ""))
        .animation(.easeOut, value: combines(
            ejectList.filter,
            ejectList.isOkToEnableAll,
            ejectList.isOkToDisableAll,
            isEnablingAll,
            isDisablingAll,
            isDeletingAll,
            isDisabledCollapsed
        ))
        .background(NavigationLink(isActive: $isErrorOccurred) {
            FailureView(
                title: NSLocalizedString("Error", comment: ""),
                error: lastError
            )
        } label: { })
        .background(NavigationLink(isActive: $isReplacing) {
            if isReplacing, let replacingPlugIn, let pendingReplaceURLs {
                InjectView(
                    ejectList.app,
                    urlList: pendingReplaceURLs,
                    sourceURLs: pendingReplaceSourceURLs ?? pendingReplaceURLs,
                    hostPreferences: replacementPreferences(for: replacingPlugIn, urls: pendingReplaceURLs),
                    replacing: replacingPlugIn
                )
            }
        } label: { })
        .background(NavigationLink(isActive: $isDependencyPresented) {
            if isDependencyPresented, let dependencyPlugIn {
                PlugInDependencyView(app: ejectList.app, plugIn: dependencyPlugIn)
            }
        } label: { })
        .onChange(of: ejectList.processingPlugIn) { plugIn in
            if let plugIn {
                togglePlugIn(plugIn)
            }
        }
    }

    private func actionPair<Leading: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            leading()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())

            trailing()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(BorderlessButtonStyle())
    }

    private func actionLabelContent(
        _ title: String,
        systemImage: String,
        showsProgress: Bool = false,
        alignment: Alignment
    ) -> some View {
        HStack(spacing: 0) {
            if alignment != .leading {
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Label {
                    Text(title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                } icon: {
                    Image(systemName: systemImage)
                }

                if showsProgress {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .transition(.opacity)
                }
            }

            if alignment != .trailing {
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
    }

    var restoreButton: some View {
        Button {
            restoreLastEnabled()
        } label: {
            actionLabelContent(
                NSLocalizedString("Restore Last Enabled", comment: ""),
                systemImage: "arrow.counterclockwise",
                showsProgress: isEnablingAll,
                alignment: .center
            )
        }
    }

    var enableAllButton: some View {
        Button {
            enableAll()
        } label: {
            enableAllButtonLabel
        }
    }

    var enableAllButtonLabel: some View {
        actionLabelContent(
            NSLocalizedString("Enable All", comment: ""),
            systemImage: "square.stack.3d.up",
            showsProgress: isEnablingAll,
            alignment: .center
        )
    }

    var disableAllButton: some View {
        Button {
            disableAll()
        } label: {
            disableAllButtonLabel
        }
    }

    var disableAllButtonLabel: some View {
        actionLabelContent(
            NSLocalizedString("Disable All", comment: ""),
            systemImage: "square.stack.3d.up.slash",
            showsProgress: isDisablingAll,
            alignment: .center
        )
    }

    var deleteAllButton: some View {
        if #available(iOS 15, *) {
            Button(role: .destructive) {
                isWarningPresented = true
            } label: {
                deleteAllButtonLabel
            }
        } else {
            Button {
                deleteAll(shouldDesist: true)
            } label: {
                deleteAllButtonLabel
            }
        }
    }

    var deleteAllButtonLabel: some View {
        ZStack {
            Label(NSLocalizedString("Eject All", comment: ""), systemImage: "eject")

            if isDeletingAll {
                HStack {
                    Spacer()

                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var enabledPlugIns: [InjectedPlugIn] {
        ejectList.injectedPlugIns.filter(\.isEnabled)
    }

    private var canRestoreLastEnabled: Bool {
        let names = Set(InjectorV3.lastEnabledPlugInNames(bid: ejectList.app.bid))
        guard !names.isEmpty else {
            return false
        }
        return ejectList.injectedPlugIns.contains {
            !$0.isEnabled && names.contains($0.url.lastPathComponent)
        }
    }

    private var enabledArchiveName: String {
        "\(ejectList.app.name)_\(ejectList.app.bid)_enabled.zip"
    }

    @ViewBuilder
    var shareEnabledControl: some View {
        if #available(iOS 16.4, *) {
            ShareLink(
                item: CompressedFileRepresentation(
                    name: enabledArchiveName,
                    urls: enabledPlugIns.map(\.url)
                ),
                preview: SharePreview(
                    String(
                        format: NSLocalizedString("%ld Plug-Ins of “%@”", comment: ""),
                        enabledPlugIns.count,
                        ejectList.app.name
                    )
                )
            ) {
                actionLabelContent(
                    NSLocalizedString("Share Enabled", comment: ""),
                    systemImage: "square.and.arrow.up",
                    alignment: .center
                )
            }
            .disabled(enabledPlugIns.isEmpty || shouldDisableActions)
        } else {
            Button {
                exportEnabled()
            } label: {
                actionLabelContent(
                    NSLocalizedString("Share Enabled", comment: ""),
                    systemImage: "square.and.arrow.up",
                    showsProgress: isExportingAll,
                    alignment: .center
                )
            }
            .disabled(enabledPlugIns.isEmpty || shouldDisableActions || isExportingAll)
        }
    }

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if #available(iOS 16.4, *) {
                ShareLink(
                    item: CompressedFileRepresentation(
                        name: "\(ejectList.app.name)_\(ejectList.app.bid)_\(UUID().uuidString.components(separatedBy: "-").last ?? "").zip",
                        urls: ejectList.injectedPlugIns.map(\.url)
                    ),
                    preview: SharePreview(
                        String(format: NSLocalizedString("%ld Plug-Ins of “%@”", comment: ""), ejectList.injectedPlugIns.count, ejectList.app.name)
                    )
                ) {
                    if isExportingAll {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .transition(.opacity)
                    } else {
                        Label(NSLocalizedString("Export All", comment: ""), systemImage: "square.and.arrow.up")
                            .transition(.opacity)
                    }
                }
                .disabled(ejectList.injectedPlugIns.isEmpty)
            } else {
                Button {
                    exportAll()
                } label: {
                    if isExportingAll {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .transition(.opacity)
                    } else {
                        Label(NSLocalizedString("Export All", comment: ""), systemImage: "square.and.arrow.up")
                            .transition(.opacity)
                    }
                }
                .disabled(ejectList.injectedPlugIns.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func deletablePlugInCell(_ plugin: InjectedPlugIn) -> some View {
        if #available(iOS 16, *) {
            plugInCell(plugin)
        } else {
            plugInCell(plugin)
                .padding(.vertical, 4)
        }
    }

    private func plugInCell(_ plugin: InjectedPlugIn) -> some View {
        PlugInCell(
            plugin,
            quickLookExport: $quickLookExport,
            onReplace: { beginReplacePick(plugin) },
            onInspect: { beginInspect(plugin) }
        )
        .environmentObject(ejectList)
    }

    private func beginReplacePick(_ plugin: InjectedPlugIn) {
        replacingPlugIn = plugin
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            isReplaceImporterPresented = true
        }
    }

    private func beginInspect(_ plugin: InjectedPlugIn) {
        dependencyPlugIn = plugin
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            isDependencyPresented = true
        }
    }

    private func handleReplaceImport(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            guard replacingPlugIn != nil, !urls.isEmpty else {
                return
            }
            AutoInjectManager.shared.captureBookmarks(for: urls)
            pendingReplaceSourceURLs = urls
            do {
                pendingReplaceURLs = try stageImportedPlugIns(urls)
            } catch {
                lastError = error
                isErrorOccurred = true
                return
            }
            let pickedDeb = urls.contains { $0.pathExtension.lowercased() == "deb" }
            if #available(iOS 15, *), pickedDeb, !isWarningHidden {
                isReplaceDebWarningPresented = true
            } else if #available(iOS 15, *) {
                isReplaceConfirmPresented = true
            } else {
                isReplacing = true
            }
        case .failure:
            break
        }
    }

    private var replaceConfirmMessage: String {
        let oldName = replacingPlugIn?.url.lastPathComponent ?? ""
        let newName = pendingReplaceURLs?.first?.lastPathComponent ?? ""
        return String(format: NSLocalizedString("Replace “%@” with “%@”?", comment: ""), oldName, newName)
    }

    private func replacementPreferences(
        for plugIn: InjectedPlugIn,
        urls: [URL]
    ) -> [String: InjectorV3.HostPreference] {
        let stored = InjectorV3.storedHostPreferences(bid: ejectList.app.bid)
        let preference = stored[plugIn.url.lastPathComponent] ?? .standard
        var mapped = [String: InjectorV3.HostPreference]()
        for url in urls {
            mapped[url.lastPathComponent] = preference
        }
        return mapped
    }

    private func stageImportedPlugIns(_ urls: [URL]) throws -> [URL] {
        let folder = InjectorV3.temporaryRoot.appendingPathComponent("Replace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var staged = [URL]()
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let dest = folder.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: dest)
            staged.append(dest)
        }
        return staged
    }

    private func discardPendingReplace() {
        if let folder = pendingReplaceURLs?.first?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: folder)
        }
        pendingReplaceURLs = nil
    }

    private var enabledFilteredPlugIns: [InjectedPlugIn] {
        ejectList.filteredPlugIns.filter(\.isEnabled)
    }

    private var disabledFilteredPlugIns: [InjectedPlugIn] {
        ejectList.filteredPlugIns.filter { !$0.isEnabled }
    }

    private var showsDisabledPlugIns: Bool {
        !ejectList.filter.searchKeyword.isEmpty || !isDisabledCollapsed
    }

    @ViewBuilder
    private var disabledPlugInRows: some View {
        disabledPlugInsDisclosure

        if showsDisabledPlugIns {
            ForEach(disabledFilteredPlugIns) {
                deletablePlugInCell($0)
            }
            .onDelete { deletePlugIns(disabledFilteredPlugIns, at: $0) }
        }
    }

    private var disabledPlugInsDisclosure: some View {
        Button {
            guard ejectList.filter.searchKeyword.isEmpty else {
                return
            }
            isDisabledCollapsed.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(NSLocalizedString("Turned Off", comment: ""))
                    .font(.subheadline)
                Spacer()
                Text("\(disabledFilteredPlugIns.count)")
                    .font(.subheadline)
                Image(systemName: showsDisabledPlugIns ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .foregroundColor(.secondary)
            .padding(.vertical, 2)
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(!ejectList.filter.searchKeyword.isEmpty)
    }

    private func deletePlugIns(_ plugIns: [InjectedPlugIn], at offsets: IndexSet) {
        var logFileURL: URL?

        do {
            let plugInsToRemove = offsets.map { plugIns[$0] }

            let enabledURLsToRemove = plugInsToRemove
                .filter { $0.isEnabled }
                .map { $0.url }

            let disabledURLsToRemove = plugInsToRemove
                .filter { !$0.isEnabled }
                .map { $0.url }

            let injector = try InjectorV3(ejectList.app.url)
            logFileURL = injector.latestLogFileURL

            if injector.appID.isEmpty {
                injector.appID = ejectList.app.bid
            }

            if injector.teamID.isEmpty {
                injector.teamID = ejectList.app.teamID
            }

            injector.useWeakReference = useWeakReference
            injector.preferMainExecutable = preferMainExecutable
            injector.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
            injector.injectStrategy = injectStrategy

            if !enabledURLsToRemove.isEmpty {
                try injector.eject(enabledURLsToRemove, shouldDesist: true)
            }

            if !disabledURLsToRemove.isEmpty {
                injector.desist(disabledURLsToRemove)
            }

            AppUpdateRestoreEngine.recordDesisted(
                bid: ejectList.app.bid,
                removedNames: plugInsToRemove.map { $0.url.lastPathComponent }
            )
            AutoInjectManager.shared.refreshRestoreStateAsync()

            ejectList.app.reload()
            ejectList.reload()
        } catch {
            DDLogError("\(error)", ddlog: InjectorV3.main.logger)

            var userInfo: [String: Any] = [
                NSLocalizedDescriptionKey: error.localizedDescription,
            ]

            if let logFileURL {
                userInfo[NSURLErrorKey] = logFileURL
            }

            let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

            lastError = nsErr
            isErrorOccurred = true
        }
    }

    private func togglePlugIn(_ plugIn: InjectedPlugIn) {
        var logFileURL: URL?

        do {
            let plugInURLsToProcess = [plugIn.url]

            let injector = try InjectorV3(ejectList.app.url)
            logFileURL = injector.latestLogFileURL

            if injector.appID.isEmpty {
                injector.appID = ejectList.app.bid
            }

            if injector.teamID.isEmpty {
                injector.teamID = ejectList.app.teamID
            }

            injector.useWeakReference = useWeakReference
            injector.preferMainExecutable = preferMainExecutable
            injector.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
            injector.injectStrategy = injectStrategy

            if plugIn.isEnabled {
                try injector.eject(plugInURLsToProcess, shouldDesist: false)
                InjectorV3.removeLastEnabledPlugInNames([plugIn.url.lastPathComponent], bid: ejectList.app.bid)
                AppUpdateRestoreEngine.recordPlugInsDisabled(
                    bid: ejectList.app.bid,
                    removedNames: [plugIn.url.lastPathComponent],
                    bundleURL: ejectList.app.url,
                    appName: ejectList.app.name
                )
            } else {
                try injector.injectUsingStoredHosts(plugInURLsToProcess, shouldPersist: false)
                AppUpdateRestoreEngine.recordActiveSnapshot(
                    bid: ejectList.app.bid,
                    bundleURL: ejectList.app.url,
                    appName: ejectList.app.name
                )
            }
            AutoInjectManager.shared.refreshRestoreStateAsync()

            ejectList.app.reload()
            ejectList.reload()
        } catch {
            DDLogError("\(error)", ddlog: InjectorV3.main.logger)

            var userInfo: [String: Any] = [
                NSLocalizedDescriptionKey: error.localizedDescription,
            ]

            if let logFileURL {
                userInfo[NSURLErrorKey] = logFileURL
            }

            let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

            lastError = nsErr
            isErrorOccurred = true
        }
    }

    private func enableAll() {
        let disabledPlugInURLs = ejectList.injectedPlugIns
            .filter { !$0.isEnabled }
            .map { $0.url }
        enablePlugIns(disabledPlugInURLs)
    }

    private func restoreLastEnabled() {
        let names = Set(InjectorV3.lastEnabledPlugInNames(bid: ejectList.app.bid))
        let urls = ejectList.injectedPlugIns
            .filter { !$0.isEnabled && names.contains($0.url.lastPathComponent) }
            .map { $0.url }
        enablePlugIns(urls)
    }

    private func enablePlugIns(_ plugInURLs: [URL]) {
        guard !plugInURLs.isEmpty else {
            return
        }

        var logFileURL: URL?

        do {
            let injector = try InjectorV3(ejectList.app.url)
            logFileURL = injector.latestLogFileURL

            if injector.appID.isEmpty {
                injector.appID = ejectList.app.bid
            }

            if injector.teamID.isEmpty {
                injector.teamID = ejectList.app.teamID
            }

            injector.useWeakReference = useWeakReference
            injector.preferMainExecutable = preferMainExecutable
            injector.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
            injector.injectStrategy = injectStrategy

            let view = viewControllerHost.viewController?
                .navigationController?.view

            view?.isUserInteractionEnabled = false

            isEnablingAll = true
            isDisablingAll = false
            isDeletingAll = false

            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    DispatchQueue.main.async {
                        ejectList.app.reload()
                        ejectList.reload()

                        isEnablingAll = false
                        isDisablingAll = false
                        isDeletingAll = false

                        view?.isUserInteractionEnabled = true
                    }
                }

                do {
                    try injector.injectUsingStoredHosts(plugInURLs, shouldPersist: false)
                    AppUpdateRestoreEngine.recordActiveSnapshot(
                        bid: ejectList.app.bid,
                        bundleURL: ejectList.app.url,
                        appName: ejectList.app.name
                    )
                    AutoInjectManager.shared.refreshRestoreStateAsync()
                } catch {
                    DispatchQueue.main.async {
                        DDLogError("\(error)", ddlog: InjectorV3.main.logger)

                        var userInfo: [String: Any] = [
                            NSLocalizedDescriptionKey: error.localizedDescription,
                        ]

                        if let logFileURL {
                            userInfo[NSURLErrorKey] = logFileURL
                        }

                        let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

                        lastError = nsErr
                        isErrorOccurred = true
                    }
                }
            }
        } catch {
            lastError = error
            isErrorOccurred = true
        }
    }

    private func disableAll() {
        let enabledNames = ejectList.injectedPlugIns
            .filter(\.isEnabled)
            .map { $0.url.lastPathComponent }
        InjectorV3.replaceLastEnabledPlugInNames(enabledNames, bid: ejectList.app.bid)
        AppUpdateRestoreEngine.recordExplicitDisableAll(
            bid: ejectList.app.bid,
            bundleURL: ejectList.app.url,
            appName: ejectList.app.name
        )
        AutoInjectManager.shared.refreshRestoreStateAsync()
        deleteAll(shouldDesist: false)
    }

    private func deleteAll(shouldDesist: Bool) {
        var logFileURL: URL?

        do {
            let injector = try InjectorV3(ejectList.app.url)
            logFileURL = injector.latestLogFileURL

            if injector.appID.isEmpty {
                injector.appID = ejectList.app.bid
            }

            if injector.teamID.isEmpty {
                injector.teamID = ejectList.app.teamID
            }

            injector.useWeakReference = useWeakReference
            injector.preferMainExecutable = preferMainExecutable
            injector.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
            injector.injectStrategy = injectStrategy

            let view = viewControllerHost.viewController?
                .navigationController?.view

            view?.isUserInteractionEnabled = false

            isEnablingAll = false
            isDisablingAll = !shouldDesist
            isDeletingAll = shouldDesist

            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    DispatchQueue.main.async {
                        ejectList.app.reload()
                        ejectList.reload()

                        isEnablingAll = false
                        isDisablingAll = false
                        isDeletingAll = false

                        view?.isUserInteractionEnabled = true
                    }
                }

                do {
                    try injector.ejectAll(shouldDesist: shouldDesist)
                    if shouldDesist {
                        AppUpdateRestoreEngine.recordDesisted(bid: ejectList.app.bid, removedNames: nil)
                        AutoInjectManager.shared.refreshRestoreStateAsync()
                    }
                } catch {
                    DispatchQueue.main.async {
                        DDLogError("\(error)", ddlog: InjectorV3.main.logger)

                        var userInfo: [String: Any] = [
                            NSLocalizedDescriptionKey: error.localizedDescription,
                        ]

                        if let logFileURL {
                            userInfo[NSURLErrorKey] = logFileURL
                        }

                        let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

                        lastError = nsErr
                        isErrorOccurred = true
                    }
                }
            }
        } catch {
            lastError = error
            isErrorOccurred = true
        }
    }

    private func exportAll() {
        let suffix = UUID().uuidString.components(separatedBy: "-").last ?? ""
        exportPlugIns(
            ejectList.injectedPlugIns,
            archiveName: "\(ejectList.app.name)_\(ejectList.app.bid)_\(suffix).zip"
        )
    }

    private func exportEnabled() {
        let suffix = UUID().uuidString.components(separatedBy: "-").last ?? ""
        exportPlugIns(
            enabledPlugIns,
            archiveName: "\(ejectList.app.name)_\(ejectList.app.bid)_enabled_\(suffix).zip"
        )
    }

    private func exportPlugIns(_ plugIns: [InjectedPlugIn], archiveName: String) {
        guard !plugIns.isEmpty else {
            return
        }

        let view = viewControllerHost.viewController?
            .navigationController?.view

        view?.isUserInteractionEnabled = false

        isExportingAll = true

        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                DispatchQueue.main.async {
                    isExportingAll = false
                    view?.isUserInteractionEnabled = true
                }
            }

            do {
                try exportZip(plugIns, archiveName: archiveName)
            } catch {
                DispatchQueue.main.async {
                    DDLogError("\(error)", ddlog: InjectorV3.main.logger)

                    lastError = error
                    isErrorOccurred = true
                }
            }
        }
    }

    private func exportZip(_ plugIns: [InjectedPlugIn], archiveName: String) throws {
        let exportURL = InjectorV3.temporaryRoot
            .appendingPathComponent("Exports_\(UUID().uuidString)", isDirectory: true)

        let fileMgr = FileManager.default
        try fileMgr.createDirectory(at: exportURL, withIntermediateDirectories: true)

        for plugin in plugIns {
            let destinationURL = exportURL.appendingPathComponent(plugin.url.lastPathComponent)
            try fileMgr.copyItem(at: plugin.url, to: destinationURL)
        }

        let zipURL = InjectorV3.temporaryRoot.appendingPathComponent(archiveName)

        try fileMgr.zipItem(at: exportURL, to: zipURL, shouldKeepParent: false)

        DispatchQueue.main.async {
            quickLookExport = zipURL
        }
    }

    @ViewBuilder
    private func paddedHeaderFooterText(_ content: String) -> some View {
        if #available(iOS 15, *) {
            Text(content)
                .font(.footnote)
        } else {
            Text(content)
                .font(.footnote)
                .padding(.horizontal, 16)
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate func plainListRow() -> some View {
        if #available(iOS 15, *) {
            self.listRowSeparator(.hidden)
        } else {
            self
        }
    }
}

@available(iOS 16.0, *)
private struct CompressedFileRepresentation: Transferable {
    let name: String
    let urls: [URL]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .zip) { archive in
            let exportURL = InjectorV3.temporaryRoot
                .appendingPathComponent("Exports_\(UUID().uuidString)", isDirectory: true)

            let fileMgr = FileManager.default
            try fileMgr.createDirectory(at: exportURL, withIntermediateDirectories: true)

            for url in archive.urls {
                let exportURL = exportURL.appendingPathComponent(url.lastPathComponent)
                try fileMgr.copyItem(at: url, to: exportURL)
            }

            let zipURL = InjectorV3.temporaryRoot
                .appendingPathComponent(archive.name)

            try fileMgr.zipItem(at: exportURL, to: zipURL, shouldKeepParent: false)

            return SentTransferredFile(zipURL)
        }
    }
}
