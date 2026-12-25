//
//  EjectListView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/20.
//

import CocoaLumberjackSwift
import SwiftUI
import SwiftUIIntrospect
import UniformTypeIdentifiers
import ZIPFoundation

struct EjectListView: View {
    enum BatchAction: Hashable {
        case enablingAll
        case restoringLastEnabled
        case disablingAll
        case deletingAll
        case exportingAll
        case exportingEnabled
    }

    enum ActiveAlert: Identifiable {
        case ejectAll
        case replaceDebWarning(URL)
        case replaceConfirm(oldName: String, newName: String)

        var id: String {
            switch self {
            case .ejectAll:
                return "ejectAll"
            case let .replaceDebWarning(url):
                return "replaceDebWarning-\(url.path)"
            case let .replaceConfirm(oldName, newName):
                return "replaceConfirm-\(oldName)-\(newName)"
            }
        }

        var title: String {
            switch self {
            case .ejectAll:
                return NSLocalizedString("Eject All", comment: "")
            case .replaceDebWarning:
                return NSLocalizedString("Notice", comment: "")
            case .replaceConfirm:
                return NSLocalizedString("Replace Plug-In", comment: "")
            }
        }
    }

    enum ActiveDestination {
        case error(Error)
        case replace(plugIn: InjectedPlugIn, urls: [URL], stagingFolder: URL)
        case dependency(InjectedPlugIn)
    }

    @StateObject var searchViewModel = AppListSearchModel()
    @StateObject var ejectList: EjectListModel

    @State var quickLookExport: URL?
    @State private var lastExportedZipFolder: URL?

    @State private var activeBatchAction: BatchAction?
    @State private var processingPlugInIDs: Set<String> = []
    @State private var isStagingImport = false

    @State private var isReplaceImporterPresented = false
    @State private var replacingPlugIn: InjectedPlugIn?
    @State private var pendingReplaceURLs: [URL]?
    @State private var pendingReplaceStagingFolder: URL?

    @State private var activeAlert: ActiveAlert?
    @State private var activeDestination: ActiveDestination?

    @AppStorage("isWarningHidden")
    var isWarningHidden: Bool = false

    @State var isDisabledCollapsed = true

    @StateObject var viewControllerHost = ViewControllerHost()

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy

    var shouldShowActions: Bool {
        !ejectList.filter.isSearching && !ejectList.filteredPlugIns.isEmpty
    }

    var isBusy: Bool {
        activeBatchAction != nil || !processingPlugInIDs.isEmpty || isStagingImport
    }

    var shouldDisableActions: Bool {
        isBusy
    }

    init(_ app: App) {
        _ejectList = StateObject(wrappedValue: EjectListModel(app))
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 15, *) {
            content
                .alert(
                    activeAlert?.title ?? "",
                    isPresented: Binding(
                        get: { activeAlert != nil },
                        set: { if !$0 { activeAlert = nil } }
                    ),
                    presenting: activeAlert
                ) { alert in
                    switch alert {
                    case .ejectAll:
                        Button(role: .destructive) {
                            deleteAll(shouldDesist: true)
                        } label: {
                            Text(NSLocalizedString("Confirm", comment: ""))
                        }
                        Button(role: .cancel) {
                            activeAlert = nil
                        } label: {
                            Text(NSLocalizedString("Cancel", comment: ""))
                        }
                    case .replaceDebWarning:
                        Button(NSLocalizedString("Continue", comment: "")) {
                            scheduleReplaceConfirmAfterDebWarning()
                        }
                        Button(role: .destructive) {
                            isWarningHidden = true
                            scheduleReplaceConfirmAfterDebWarning()
                        } label: {
                            Text(NSLocalizedString("Continue and Don’t Show Again", comment: ""))
                        }
                        Button(NSLocalizedString("Cancel", comment: ""), role: .cancel) {
                            discardPendingReplace()
                        }
                    case .replaceConfirm:
                        Button(NSLocalizedString("Replace Plug-In", comment: ""), role: .destructive) {
                            commitPendingReplace()
                        }
                        Button(NSLocalizedString("Cancel", comment: ""), role: .cancel) {
                            discardPendingReplace()
                        }
                    }
                } message: { alert in
                    switch alert {
                    case .ejectAll:
                        Text(NSLocalizedString("Are you sure you want to eject all plug-ins? This action cannot be undone.", comment: ""))
                    case let .replaceDebWarning(url):
                        Text(OptionView.warningMessage([url]))
                    case let .replaceConfirm(oldName, newName):
                        Text(String(format: NSLocalizedString("Replace “%@” with “%@”?", comment: ""), oldName, newName))
                    }
                }
        } else {
            content
                .alert(item: $activeAlert) { alert in
                    switch alert {
                    case .ejectAll:
                        return Alert(
                            title: Text(alert.title),
                            message: Text(NSLocalizedString("Are you sure you want to eject all plug-ins? This action cannot be undone.", comment: "")),
                            primaryButton: .destructive(Text(NSLocalizedString("Confirm", comment: ""))) {
                                deleteAll(shouldDesist: true)
                            },
                            secondaryButton: .cancel(Text(NSLocalizedString("Cancel", comment: "")))
                        )
                    case let .replaceDebWarning(url):
                        return Alert(
                            title: Text(alert.title),
                            message: Text(OptionView.warningMessage([url])),
                            primaryButton: .default(Text(NSLocalizedString("Continue", comment: ""))) {
                                scheduleReplaceConfirmAfterDebWarning()
                            },
                            secondaryButton: .cancel(Text(NSLocalizedString("Cancel", comment: ""))) {
                                discardPendingReplace()
                            }
                        )
                    case let .replaceConfirm(oldName, newName):
                        return Alert(
                            title: Text(alert.title),
                            message: Text(String(format: NSLocalizedString("Replace “%@” with “%@”?", comment: ""), oldName, newName)),
                            primaryButton: .destructive(Text(NSLocalizedString("Replace Plug-In", comment: ""))) {
                                commitPendingReplace()
                            },
                            secondaryButton: .cancel(Text(NSLocalizedString("Cancel", comment: ""))) {
                                discardPendingReplace()
                            }
                        )
                    }
                }
        }
    }

    var content: some View {
        ZStack {
            refreshableListView
                .toolbar { toolbarContent }
                .animation(.easeOut, value: activeBatchAction)
                .quickLookPreview($quickLookExport)
                .onChange(of: quickLookExport) { url in
                    if url == nil, let folder = lastExportedZipFolder {
                        lastExportedZipFolder = nil
                        cleanupFolder(folder)
                    }
                }
                .fileImporter(
                    isPresented: $isReplaceImporterPresented,
                    allowedContentTypes: OptionView.supportedImportTypes,
                    allowsMultipleSelection: false
                ) { result in
                    handleReplaceImport(result)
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
                        .fill(Color(.secondarySystemBackground))
                        .shadow(color: Color.black.opacity(0.15), radius: 12, x: 0, y: 4)
                )
            }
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
                    if ejectList.filter.isSearching {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                            Text(NSLocalizedString("No Matching Plug-Ins", comment: ""))
                        }
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                    } else {
                        EmptyView()
                    }
                } header: {
                    if !ejectList.filter.isSearching {
                        paddedHeaderFooterText(NSLocalizedString("No Injected Plug-Ins", comment: ""))
                    }
                }
            }

            if !enabledFilteredPlugIns.isEmpty {
                Section {
                    plugInRows(enabledFilteredPlugIns)
                } header: {
                    paddedHeaderFooterText(
                        String(
                            format: NSLocalizedString("Injected Plug-Ins (%d)", comment: ""),
                            enabledFilteredPlugIns.count
                        )
                    )
                }
            }

            if !disabledFilteredPlugIns.isEmpty {
                Section {
                    disabledPlugInRows
                } header: {
                    paddedHeaderFooterText(
                        String(
                            format: NSLocalizedString("%ld Turned Off", comment: ""),
                            disabledFilteredPlugIns.count
                        )
                    )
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
                            .foregroundColor((shouldDisableActions || !ejectList.isOkToEnableAll) ? .secondary : .accentColor)
                    } trailing: {
                        disableAllButton
                            .disabled(shouldDisableActions || !ejectList.isOkToDisableAll)
                            .foregroundColor((shouldDisableActions || !ejectList.isOkToDisableAll) ? .secondary : .accentColor)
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
            activeBatchAction,
            processingPlugInIDs,
            isDisabledCollapsed
        ))
        .background(
            NavigationLink(
                isActive: Binding(
                    get: { activeDestination != nil },
                    set: { isActive in
                        if !isActive {
                            handleDestinationDismissed()
                        }
                    }
                )
            ) {
                destinationView
            } label: {
                EmptyView()
            }
        )
    }

    @ViewBuilder
    private var destinationView: some View {
        switch activeDestination {
        case let .error(error):
            FailureView(
                title: NSLocalizedString("Error", comment: ""),
                error: error
            )
        case let .replace(plugIn, urls, _):
            InjectView(
                ejectList.app,
                urlList: urls,
                hostPreferences: replacementPreferences(for: plugIn, urls: urls),
                replacing: plugIn
            )
        case let .dependency(plugIn):
            PlugInDependencyView(app: ejectList.app, plugIn: plugIn)
                .id(plugIn.id)
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder
    private func plugInRows(_ plugIns: [InjectedPlugIn]) -> some View {
        if #available(iOS 15, *) {
            ForEach(plugIns) { plugin in
                deletablePlugInCell(plugin)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button {
                            beginReplacePick(plugin, fromContextMenu: false)
                        } label: {
                            Label(NSLocalizedString("Replace", comment: ""), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .tint(.orange)
                        .disabled(isBusy)

                        Button {
                            beginInspect(plugin)
                        } label: {
                            Label(NSLocalizedString("Dependencies", comment: ""), systemImage: "link")
                        }
                        .tint(.blue)
                        .disabled(isBusy)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            deletePlugIns([plugin])
                        } label: {
                            Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
                        }
                        .disabled(isBusy)
                    }
            }
        } else {
            ForEach(plugIns) { plugin in
                deletablePlugInCell(plugin)
            }
            .onDelete { offsets in
                deletePlugIns(plugIns, at: offsets)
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
                showsProgress: activeBatchAction == .restoringLastEnabled,
                alignment: .center
            )
        }
    }

    var enableAllButton: some View {
        Button {
            enableAll()
        } label: {
            actionLabelContent(
                NSLocalizedString("Enable All", comment: ""),
                systemImage: "square.stack.3d.up",
                showsProgress: activeBatchAction == .enablingAll,
                alignment: .center
            )
        }
    }

    var disableAllButton: some View {
        Button {
            disableAll()
        } label: {
            actionLabelContent(
                NSLocalizedString("Disable All", comment: ""),
                systemImage: "square.stack.3d.up.slash",
                showsProgress: activeBatchAction == .disablingAll,
                alignment: .center
            )
        }
    }

    @ViewBuilder
    var deleteAllButton: some View {
        if #available(iOS 15, *) {
            Button(role: .destructive) {
                activeAlert = .ejectAll
            } label: {
                deleteAllButtonLabel
            }
        } else {
            Button {
                activeAlert = .ejectAll
            } label: {
                deleteAllButtonLabel
            }
        }
    }

    var deleteAllButtonLabel: some View {
        ZStack {
            Label(NSLocalizedString("Eject All", comment: ""), systemImage: "eject")

            if activeBatchAction == .deletingAll {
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

    private static func sanitizedArchiveComponent(_ value: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = value
            .components(separatedBy: forbidden)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "App" : cleaned
    }

    private var sanitizedAppName: String {
        Self.sanitizedArchiveComponent(ejectList.app.name)
    }

    private var sanitizedBid: String {
        Self.sanitizedArchiveComponent(ejectList.app.bid)
    }

    private var enabledArchiveName: String {
        "\(sanitizedAppName)_\(sanitizedBid)_enabled.zip"
    }

    private var allArchiveName: String {
        "\(sanitizedAppName)_\(sanitizedBid)_all.zip"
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
                    showsProgress: activeBatchAction == .exportingEnabled,
                    alignment: .center
                )
            }
            .disabled(enabledPlugIns.isEmpty || shouldDisableActions)
        }
    }

    @ToolbarContentBuilder
    var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if #available(iOS 16.4, *) {
                ShareLink(
                    item: CompressedFileRepresentation(
                        name: allArchiveName,
                        urls: ejectList.injectedPlugIns.map(\.url)
                    ),
                    preview: SharePreview(
                        String(
                            format: NSLocalizedString("%ld Plug-Ins of “%@”", comment: ""),
                            ejectList.injectedPlugIns.count,
                            ejectList.app.name
                        )
                    )
                ) {
                    Label(NSLocalizedString("Export All", comment: ""), systemImage: "square.and.arrow.up")
                }
                .disabled(ejectList.injectedPlugIns.isEmpty || shouldDisableActions)
            } else {
                Button {
                    exportAll()
                } label: {
                    if activeBatchAction == .exportingAll {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .transition(.opacity)
                    } else {
                        Label(NSLocalizedString("Export All", comment: ""), systemImage: "square.and.arrow.up")
                            .transition(.opacity)
                    }
                }
                .disabled(ejectList.injectedPlugIns.isEmpty || shouldDisableActions)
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
            isProcessing: processingPlugInIDs.contains(plugin.id),
            isInteractionDisabled: activeBatchAction != nil || isStagingImport,
            onToggle: { targetEnabled in
                togglePlugIn(plugin, targetEnabled: targetEnabled)
            },
            onReplace: {
                beginReplacePick(plugin, fromContextMenu: true)
            },
            onInspect: {
                beginInspect(plugin)
            },
            onDelete: {
                deletePlugIns([plugin])
            }
        )
        .environmentObject(ejectList)
    }

    private func beginReplacePick(_ plugin: InjectedPlugIn, fromContextMenu: Bool) {
        guard !isBusy else {
            return
        }
        discardPendingReplace()
        replacingPlugIn = plugin
        if fromContextMenu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard replacingPlugIn?.id == plugin.id else {
                    return
                }
                isReplaceImporterPresented = true
            }
        } else {
            isReplaceImporterPresented = true
        }
    }

    private func beginInspect(_ plugin: InjectedPlugIn) {
        activeDestination = .dependency(plugin)
    }

    private func handleDestinationDismissed() {
        let previous = activeDestination
        activeDestination = nil

        switch previous {
        case let .replace(_, _, stagingFolder):
            cleanupFolder(stagingFolder)
            replacingPlugIn = nil
            pendingReplaceURLs = nil
            pendingReplaceStagingFolder = nil
            ejectList.app.reload()
            ejectList.reload()
        case .dependency, .error, nil:
            break
        }
    }

    private func handleReplaceImport(_ result: Result<[URL], any Error>) {
        switch result {
        case let .success(urls):
            guard let targetPlugIn = replacingPlugIn, !urls.isEmpty else {
                discardPendingReplace()
                return
            }
            isStagingImport = true
            DispatchQueue.global(qos: .userInitiated).async {
                AutoInjectManager.shared.captureBookmarks(for: urls)
                do {
                    let staged = try Self.stageImportedPlugIns(urls, prefix: "Replace")
                    DispatchQueue.main.async {
                        isStagingImport = false
                        guard replacingPlugIn?.id == targetPlugIn.id else {
                            cleanupFolder(staged.folder)
                            return
                        }
                        pendingReplaceURLs = staged.urls
                        pendingReplaceStagingFolder = staged.folder

                        let pickedDeb = staged.urls.contains { $0.pathExtension.lowercased() == "deb" }
                        if pickedDeb, !isWarningHidden, let debURL = staged.urls.first(where: { $0.pathExtension.lowercased() == "deb" }) {
                            activeAlert = .replaceDebWarning(debURL)
                        } else if let newName = staged.urls.first?.lastPathComponent {
                            activeAlert = .replaceConfirm(
                                oldName: targetPlugIn.url.lastPathComponent,
                                newName: newName
                            )
                        } else {
                            discardPendingReplace()
                        }
                    }
                } catch {
                    DispatchQueue.main.async {
                        isStagingImport = false
                        discardPendingReplace()
                        presentError(error)
                    }
                }
            }
        case let .failure(error):
            discardPendingReplace()
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
                return
            }
            presentError(error)
        }
    }

    private func scheduleReplaceConfirmAfterDebWarning() {
        guard let oldName = replacingPlugIn?.url.lastPathComponent,
              let newName = pendingReplaceURLs?.first?.lastPathComponent
        else {
            discardPendingReplace()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard replacingPlugIn != nil, pendingReplaceURLs != nil else {
                return
            }
            activeAlert = .replaceConfirm(oldName: oldName, newName: newName)
        }
    }

    private func commitPendingReplace() {
        guard let plugIn = replacingPlugIn,
              let urls = pendingReplaceURLs,
              let stagingFolder = pendingReplaceStagingFolder
        else {
            discardPendingReplace()
            return
        }
        replacingPlugIn = nil
        pendingReplaceURLs = nil
        pendingReplaceStagingFolder = nil
        activeDestination = .replace(plugIn: plugIn, urls: urls, stagingFolder: stagingFolder)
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

    private static func stageImportedPlugIns(_ urls: [URL], prefix: String) throws -> (urls: [URL], folder: URL) {
        let fileManager = FileManager.default
        let folder = InjectorV3.temporaryRoot
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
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

    private func discardPendingReplace() {
        if let folder = pendingReplaceStagingFolder ?? pendingReplaceURLs?.first?.deletingLastPathComponent() {
            cleanupFolder(folder)
        }
        pendingReplaceStagingFolder = nil
        pendingReplaceURLs = nil
        replacingPlugIn = nil
    }

    private func cleanupFolder(_ folder: URL) {
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func presentError(_ error: Error) {
        activeDestination = .error(error)
    }

    private var enabledFilteredPlugIns: [InjectedPlugIn] {
        ejectList.filteredPlugIns.filter(\.isEnabled)
    }

    private var disabledFilteredPlugIns: [InjectedPlugIn] {
        ejectList.filteredPlugIns.filter { !$0.isEnabled }
    }

    private var shouldAutoExpandDisabled: Bool {
        !ejectList.filter.searchKeyword.isEmpty || enabledFilteredPlugIns.isEmpty
    }

    private var showsDisabledPlugIns: Bool {
        shouldAutoExpandDisabled || !isDisabledCollapsed
    }

    @ViewBuilder
    private var disabledPlugInRows: some View {
        if !shouldAutoExpandDisabled {
            disabledPlugInsDisclosure
        }

        if showsDisabledPlugIns {
            plugInRows(disabledFilteredPlugIns)
        }
    }

    private var disabledPlugInsDisclosure: some View {
        Button {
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
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    private struct InjectorConfiguration {
        let appURL: URL
        let bid: String
        let teamID: String
        let appName: String
        let useWeakReference: Bool
        let preferMainExecutable: Bool
        let useFrameworkEnumerationFallback: Bool
        let injectStrategy: InjectorV3.Strategy
    }

    private func currentInjectorConfiguration() -> InjectorConfiguration {
        InjectorConfiguration(
            appURL: ejectList.app.url,
            bid: ejectList.app.bid,
            teamID: ejectList.app.teamID,
            appName: ejectList.app.name,
            useWeakReference: useWeakReference,
            preferMainExecutable: preferMainExecutable,
            useFrameworkEnumerationFallback: useFrameworkEnumerationFallback,
            injectStrategy: injectStrategy
        )
    }

    private static func makeInjector(config: InjectorConfiguration) throws -> InjectorV3 {
        let injector = try InjectorV3(config.appURL)

        if injector.appID.isEmpty {
            injector.appID = config.bid
        }

        if injector.teamID.isEmpty {
            injector.teamID = config.teamID
        }

        injector.useWeakReference = config.useWeakReference
        injector.preferMainExecutable = config.preferMainExecutable
        injector.useFrameworkEnumerationFallback = config.useFrameworkEnumerationFallback
        injector.injectStrategy = config.injectStrategy

        return injector
    }

    private static func makeLoggedError(_ error: Error, injector: InjectorV3?) -> NSError {
        let activeLogger = injector?.logger ?? InjectorV3.main.logger
        DDLogError("\(error)", ddlog: activeLogger)
        injector?.logger.flushLog()

        var userInfo: [String: Any] = [
            NSLocalizedDescriptionKey: error.localizedDescription,
        ]
        if let logFileURL = injector?.latestLogFileURL {
            userInfo[NSURLErrorKey] = logFileURL
        }
        return NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)
    }

    private func deletePlugIns(_ plugIns: [InjectedPlugIn], at offsets: IndexSet) {
        let plugInsToRemove = offsets.compactMap { idx -> InjectedPlugIn? in
            guard idx >= 0 && idx < plugIns.count else { return nil }
            return plugIns[idx]
        }
        deletePlugIns(plugInsToRemove)
    }

    private func deletePlugIns(_ plugInsToRemove: [InjectedPlugIn]) {
        guard !plugInsToRemove.isEmpty, activeBatchAction == nil else {
            return
        }

        let idsToRemove = plugInsToRemove.map(\.id)
        for id in idsToRemove {
            processingPlugInIDs.insert(id)
        }

        let config = currentInjectorConfiguration()
        let enabledURLsToRemove = plugInsToRemove.filter(\.isEnabled).map(\.url)
        let disabledURLsToRemove = plugInsToRemove.filter { !$0.isEnabled }.map(\.url)
        let removedNames = plugInsToRemove.map { $0.url.lastPathComponent }

        DispatchQueue.global(qos: .userInitiated).async {
            var activeInjector: InjectorV3?
            var capturedError: NSError?

            do {
                let injector = try Self.makeInjector(config: config)
                activeInjector = injector

                if !enabledURLsToRemove.isEmpty {
                    try injector.eject(enabledURLsToRemove, shouldDesist: true)
                }

                if !disabledURLsToRemove.isEmpty {
                    injector.desist(disabledURLsToRemove)
                }

                AppUpdateRestoreEngine.recordDesisted(
                    bid: config.bid,
                    removedNames: removedNames
                )
                AutoInjectManager.shared.refreshRestoreStateAsync()
            } catch {
                capturedError = Self.makeLoggedError(error, injector: activeInjector)
            }

            DispatchQueue.main.async {
                for id in idsToRemove {
                    processingPlugInIDs.remove(id)
                }
                ejectList.app.reload()
                ejectList.reload()
                if let capturedError {
                    presentError(capturedError)
                }
            }
        }
    }

    private func togglePlugIn(_ plugIn: InjectedPlugIn, targetEnabled: Bool) {
        guard plugIn.isEnabled != targetEnabled,
              activeBatchAction == nil,
              !processingPlugInIDs.contains(plugIn.id)
        else {
            return
        }

        processingPlugInIDs.insert(plugIn.id)
        let config = currentInjectorConfiguration()

        DispatchQueue.global(qos: .userInitiated).async {
            var activeInjector: InjectorV3?
            var capturedError: NSError?

            do {
                let injector = try Self.makeInjector(config: config)
                activeInjector = injector
                let plugInURLsToProcess = [plugIn.url]

                if plugIn.isEnabled {
                    try injector.eject(plugInURLsToProcess, shouldDesist: false)
                    InjectorV3.removeLastEnabledPlugInNames([plugIn.url.lastPathComponent], bid: config.bid)
                    AppUpdateRestoreEngine.recordPlugInsDisabled(
                        bid: config.bid,
                        removedNames: [plugIn.url.lastPathComponent],
                        bundleURL: config.appURL,
                        appName: config.appName
                    )
                } else {
                    try injector.injectUsingStoredHosts(plugInURLsToProcess, shouldPersist: false)
                    AppUpdateRestoreEngine.recordActiveSnapshot(
                        bid: config.bid,
                        bundleURL: config.appURL,
                        appName: config.appName
                    )
                }
                AutoInjectManager.shared.refreshRestoreStateAsync()
            } catch {
                capturedError = Self.makeLoggedError(error, injector: activeInjector)
            }

            DispatchQueue.main.async {
                processingPlugInIDs.remove(plugIn.id)
                ejectList.app.reload()
                ejectList.reload()
                if let capturedError {
                    presentError(capturedError)
                }
            }
        }
    }

    private func enableAll() {
        let disabledPlugInURLs = ejectList.injectedPlugIns
            .filter { !$0.isEnabled }
            .map(\.url)
        enablePlugIns(disabledPlugInURLs, action: .enablingAll)
    }

    private func restoreLastEnabled() {
        let names = Set(InjectorV3.lastEnabledPlugInNames(bid: ejectList.app.bid))
        let urls = ejectList.injectedPlugIns
            .filter { !$0.isEnabled && names.contains($0.url.lastPathComponent) }
            .map(\.url)
        enablePlugIns(urls, action: .restoringLastEnabled)
    }

    private func enablePlugIns(_ plugInURLs: [URL], action: BatchAction) {
        guard !plugInURLs.isEmpty, !isBusy else {
            return
        }

        let config = currentInjectorConfiguration()
        let view = viewControllerHost.viewController?.navigationController?.view
        view?.isUserInteractionEnabled = false
        activeBatchAction = action

        DispatchQueue.global(qos: .userInitiated).async {
            var activeInjector: InjectorV3?
            var capturedError: NSError?

            do {
                let injector = try Self.makeInjector(config: config)
                activeInjector = injector
                try injector.injectUsingStoredHosts(plugInURLs, shouldPersist: false)
                AppUpdateRestoreEngine.recordActiveSnapshot(
                    bid: config.bid,
                    bundleURL: config.appURL,
                    appName: config.appName
                )
                AutoInjectManager.shared.refreshRestoreStateAsync()
            } catch {
                capturedError = Self.makeLoggedError(error, injector: activeInjector)
            }

            DispatchQueue.main.async {
                ejectList.app.reload()
                ejectList.reload()
                activeBatchAction = nil
                view?.isUserInteractionEnabled = true
                if let capturedError {
                    presentError(capturedError)
                }
            }
        }
    }

    private func disableAll() {
        let enabledNames = ejectList.injectedPlugIns
            .filter(\.isEnabled)
            .map { $0.url.lastPathComponent }
        deleteAll(shouldDesist: false, enabledNamesSnapshot: enabledNames)
    }

    private func deleteAll(shouldDesist: Bool, enabledNamesSnapshot: [String] = []) {
        guard !isBusy else {
            return
        }

        let config = currentInjectorConfiguration()
        let view = viewControllerHost.viewController?.navigationController?.view
        view?.isUserInteractionEnabled = false
        activeBatchAction = shouldDesist ? .deletingAll : .disablingAll

        DispatchQueue.global(qos: .userInitiated).async {
            var activeInjector: InjectorV3?
            var capturedError: NSError?

            do {
                let injector = try Self.makeInjector(config: config)
                activeInjector = injector
                try injector.ejectAll(shouldDesist: shouldDesist)

                if shouldDesist {
                    AppUpdateRestoreEngine.recordDesisted(bid: config.bid, removedNames: nil)
                    AutoInjectManager.shared.refreshRestoreStateAsync()
                } else {
                    InjectorV3.replaceLastEnabledPlugInNames(enabledNamesSnapshot, bid: config.bid)
                    AppUpdateRestoreEngine.recordExplicitDisableAll(
                        bid: config.bid,
                        bundleURL: config.appURL,
                        appName: config.appName
                    )
                    AutoInjectManager.shared.refreshRestoreStateAsync()
                }
            } catch {
                capturedError = Self.makeLoggedError(error, injector: activeInjector)
            }

            DispatchQueue.main.async {
                ejectList.app.reload()
                ejectList.reload()
                activeBatchAction = nil
                view?.isUserInteractionEnabled = true
                if let capturedError {
                    presentError(capturedError)
                }
            }
        }
    }

    private func exportAll() {
        exportPlugIns(
            ejectList.injectedPlugIns,
            archiveName: allArchiveName,
            action: .exportingAll
        )
    }

    private func exportEnabled() {
        exportPlugIns(
            enabledPlugIns,
            archiveName: enabledArchiveName,
            action: .exportingEnabled
        )
    }

    private func exportPlugIns(_ plugIns: [InjectedPlugIn], archiveName: String, action: BatchAction) {
        guard !plugIns.isEmpty, !isBusy else {
            return
        }

        let urls = plugIns.map(\.url)
        let view = viewControllerHost.viewController?.navigationController?.view
        view?.isUserInteractionEnabled = false
        activeBatchAction = action

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let exported = try Self.exportZip(urls, archiveName: archiveName)
                DispatchQueue.main.async {
                    if let oldFolder = lastExportedZipFolder {
                        cleanupFolder(oldFolder)
                    }
                    lastExportedZipFolder = exported.outputFolder
                    activeBatchAction = nil
                    view?.isUserInteractionEnabled = true
                    quickLookExport = exported.zipURL
                }
            } catch {
                DDLogError("\(error)", ddlog: InjectorV3.main.logger)
                DispatchQueue.main.async {
                    activeBatchAction = nil
                    view?.isUserInteractionEnabled = true
                    presentError(error)
                }
            }
        }
    }

    private static func exportZip(_ urls: [URL], archiveName: String) throws -> (zipURL: URL, outputFolder: URL) {
        let fileMgr = FileManager.default
        let stagingDir = InjectorV3.temporaryRoot
            .appendingPathComponent("Exports_\(UUID().uuidString)", isDirectory: true)
        let outputDir = InjectorV3.temporaryRoot
            .appendingPathComponent("ExportZip_\(UUID().uuidString)", isDirectory: true)

        try fileMgr.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            try? fileMgr.removeItem(at: stagingDir)
        }

        for url in urls {
            let destinationURL = stagingDir.appendingPathComponent(url.lastPathComponent)
            if fileMgr.fileExists(atPath: destinationURL.path) {
                try? fileMgr.removeItem(at: destinationURL)
            }
            try fileMgr.copyItem(at: url, to: destinationURL)
        }

        try fileMgr.createDirectory(at: outputDir, withIntermediateDirectories: true)
        let zipURL = outputDir.appendingPathComponent(archiveName)

        do {
            try fileMgr.zipItem(at: stagingDir, to: zipURL, shouldKeepParent: false)
        } catch {
            try? fileMgr.removeItem(at: outputDir)
            throw error
        }

        return (zipURL, outputDir)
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
            let fileMgr = FileManager.default
            let stagingDir = InjectorV3.temporaryRoot
                .appendingPathComponent("Exports_\(UUID().uuidString)", isDirectory: true)
            let outputDir = InjectorV3.temporaryRoot
                .appendingPathComponent("ExportZip_\(UUID().uuidString)", isDirectory: true)

            try fileMgr.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            defer {
                try? fileMgr.removeItem(at: stagingDir)
            }

            for url in archive.urls {
                let destinationURL = stagingDir.appendingPathComponent(url.lastPathComponent)
                if fileMgr.fileExists(atPath: destinationURL.path) {
                    try? fileMgr.removeItem(at: destinationURL)
                }
                try fileMgr.copyItem(at: url, to: destinationURL)
            }

            try fileMgr.createDirectory(at: outputDir, withIntermediateDirectories: true)
            let zipURL = outputDir.appendingPathComponent(archive.name)

            do {
                try fileMgr.zipItem(at: stagingDir, to: zipURL, shouldKeepParent: false)
            } catch {
                try? fileMgr.removeItem(at: outputDir)
                throw error
            }

            return SentTransferredFile(zipURL)
        }
    }
}
