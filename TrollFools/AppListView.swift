//
//  AppListView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import CocoaLumberjackSwift
import OrderedCollections
import SwiftUI
import SwiftUIIntrospect

typealias Scope = AppListModel.Scope

struct AppListView: View {
    enum ActiveSheet: Identifiable {
        case selector(URLIdentifiable)
        case autoInject(App?)

        var id: String {
            switch self {
            case let .selector(url): return "selector-\(url.id)"
            case let .autoInject(app): return "autoInject-\(app?.bid ?? "all")"
            }
        }
    }

    private struct OperationErrorAlert: Identifiable {
        let id = UUID()
        let message: String
    }

    let isPad: Bool = UIDevice.current.userInterfaceIdiom == .pad

    @Binding var deferredOpenURL: URL?

    @StateObject var searchViewModel = AppListSearchModel()
    @EnvironmentObject var appList: AppListModel
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.presentationMode) var presentationMode

    @State var activeSheet: ActiveSheet? = nil
    @State var selectedIndex: String? = nil

    @State var isWarningPresented = false
    @State var temporaryOpenedURL: URLIdentifiable? = nil
    @State var pendingOpenedURL: URLIdentifiable? = nil
    @State private var operationError: OperationErrorAlert? = nil

    @State var latestVersionString: String?

    @AppStorage("isAdvertisementHiddenV2")
    var isAdvertisementHidden: Bool = false

    @AppStorage("isWarningHidden")
    var isWarningHidden: Bool = false

    init(deferredOpenURL: Binding<URL?> = .constant(nil)) {
        _deferredOpenURL = deferredOpenURL
    }

    var shouldShowAdvertisement: Bool {
        !isAdvertisementHidden &&
            !appList.filter.isSearching &&
            !appList.filter.showPatchedOnly &&
            !appList.isRebuildNeeded &&
            !appList.isSelectorMode
    }

    var shouldShowRebuildBanner: Bool {
        AppListModel.hasTrollStore && appList.isRebuildNeeded
    }

    var shouldShowUpgradeBanner: Bool {
        !appList.isSelectorMode && appList.activeScope == .all && latestVersionString != nil
    }

    var topSectionFooterText: String {
        guard !appList.filter.isSearching && !appList.filter.showPatchedOnly && !appList.isRebuildNeeded else {
            return ""
        }
        if appList.activeScope == .system {
            return NSLocalizedString("Only removable system applications are eligible and listed.", comment: "")
        }
        if appList.activeScope != .troll && appList.unsupportedCount > 0 {
            return String(format: NSLocalizedString("And %d more unsupported user applications.", comment: ""), appList.unsupportedCount)
        }
        return ""
    }

    var shouldShowTopSection: Bool {
        shouldShowRebuildBanner || shouldShowUpgradeBanner || !topSectionFooterText.isEmpty
    }

    var scrollerIndexes: [String] {
        var keys = appList.activeScopeApps.keys.elements
        if !appList.favoriteApps.isEmpty {
            keys.insert("★", at: 0)
        }
        return keys
    }

    var appString: String {
        let appNameString = Bundle.main.infoDictionary?["CFBundleName"] as? String ?? "TrollFools"
        let appVersionString = String(
            format: "v%@ (%@)",
            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
            Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        )

        let appStringFormat = """
        %@ %@
        %@ © 2024-%d %@
        """

        return String(
            format: appStringFormat,
            appNameString, appVersionString,
            NSLocalizedString("Copyright", comment: ""),
            Calendar.current.component(.year, from: Date()),
            NSLocalizedString("Lessica, huami1314, iosdump and other contributors", comment: "")
        )
    }

    var body: some View {
        if #available(iOS 15, *) {
            content
                .alert(
                    NSLocalizedString("Notice", comment: ""),
                    isPresented: $isWarningPresented,
                    presenting: temporaryOpenedURL
                ) { result in
                    Button {
                        temporaryOpenedURL = nil
                        activeSheet = .selector(result)
                    } label: {
                        Text(NSLocalizedString("Continue", comment: ""))
                    }
                    Button(role: .destructive) {
                        temporaryOpenedURL = nil
                        activeSheet = .selector(result)
                        isWarningHidden = true
                    } label: {
                        Text(NSLocalizedString("Continue and Don’t Show Again", comment: ""))
                    }
                    Button(role: .cancel) {
                        temporaryOpenedURL = nil
                        isWarningPresented = false
                    } label: {
                        Text(NSLocalizedString("Cancel", comment: ""))
                    }
                } message: {
                    Text(OptionView.warningMessage([$0.url]))
                }
        } else {
            content
                .alert(item: $temporaryOpenedURL) { result in
                    Alert(
                        title: Text(NSLocalizedString("Notice", comment: "")),
                        message: Text(OptionView.warningMessage([result.url])),
                        primaryButton: .default(Text(NSLocalizedString("Continue", comment: ""))) {
                            activeSheet = .selector(result)
                        },
                        secondaryButton: .cancel(Text(NSLocalizedString("Cancel", comment: "")))
                    )
                }
        }
    }

    var content: some View {
        ZStack(alignment: .bottom) {
            styledNavigationView
                .alert(item: $operationError) { errorAlert in
                    Alert(
                        title: Text(NSLocalizedString("Error", comment: "")),
                        message: Text(errorAlert.message),
                        dismissButton: .default(Text(NSLocalizedString("Done", comment: "")))
                    )
                }
                .sheet(item: $activeSheet, onDismiss: {
                    if let pending = pendingOpenedURL {
                        pendingOpenedURL = nil
                        DispatchQueue.main.async {
                            presentIncomingURL(pending)
                        }
                    }
                }) { sheet in
                    switch sheet {
                    case let .selector(urlWrapper):
                        SelectorAppListSheet(selectorURL: urlWrapper.url)
                    case let .autoInject(focusApp):
                        AutoInjectView(focusApp: focusApp)
                            .environmentObject(appList)
                    }
                }
                .onOpenURL { url in
                    guard !appList.isSelectorMode else { return }
                    handleIncomingURL(url)
                }
                .onAppear {
                    Self.scopeChangeFeedback.prepare()
                    guard !appList.isSelectorMode else { return }

                    if let pendingURL = deferredOpenURL {
                        deferredOpenURL = nil
                        DispatchQueue.main.async {
                            handleIncomingURL(pendingURL)
                        }
                    }

                    if Double.random(in: 0 ..< 1) < 0.1 {
                        isAdvertisementHidden = false
                    }

                    CheckUpdateManager.shared.checkUpdateIfNeeded { latestVersion, _ in
                        DispatchQueue.main.async {
                            withAnimation {
                                latestVersionString = latestVersion?.tagName
                            }
                        }
                    }
                }

            if !appList.isSelectorMode {
                AutoInjectRootBannerOverlay()
                    .padding(.bottom, 12)
                    .zIndex(20)
            }
        }
    }

    @ViewBuilder
    var styledNavigationView: some View {
        if isPad && !appList.isSelectorMode {
            navigationView
                .navigationViewStyle(DefaultNavigationViewStyle())
        } else {
            navigationView
                .navigationViewStyle(StackNavigationViewStyle())
        }
    }

    var navigationView: some View {
        NavigationView {
            ScrollViewReader { reader in
                refreshableListView
                    .overlay(
                        Group {
                            if verticalSizeClass == .regular && scrollerIndexes.count > 1 {
                                IndexableScroller(
                                    indexes: scrollerIndexes,
                                    currentIndex: $selectedIndex
                                )
                                .padding(.trailing, 2)
                                .accessibilityHidden(true)
                            }
                        },
                        alignment: .trailing
                    )
                    .overlay(
                        ScopeSwipeAnchor { delta in
                            shiftScope(by: delta)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    )
                    .onChange(of: selectedIndex) { index in
                        guard let index else { return }
                        if index == "★" {
                            reader.scrollTo("AppSection-Favorites", anchor: .top)
                        } else {
                            reader.scrollTo("AppSection-\(index)", anchor: .top)
                        }
                    }
            }

            // Detail view shown when nothing has been selected
            if !appList.isSelectorMode {
                PlaceholderView()
            }
        }
    }

    @ViewBuilder
    var refreshableListView: some View {
        if #available(iOS 15, *) {
            searchableListView
                .refreshable {
                    await appList.reloadAsync(resetRebuildNeeded: true)
                }
        } else {
            searchableListView
                .introspect(.list, on: .iOS(.v14)) { [weak appList] tableView in
                    if tableView.refreshControl == nil {
                        let refreshControl = UIRefreshControl()
                        refreshControl.addAction(UIAction { [weak appList] action in
                            guard let appList else {
                                (action.sender as? UIRefreshControl)?.endRefreshing()
                                return
                            }
                            appList.reload(resetRebuildNeeded: true) {
                                (action.sender as? UIRefreshControl)?.endRefreshing()
                            }
                        }, for: .valueChanged)
                        tableView.refreshControl = refreshControl
                    }
                }
        }
    }

    var searchableListView: some View {
        listView
            .onChange(of: appList.filter.showPatchedOnly) { showPatchedOnly in
                if let searchBar = searchViewModel.searchController?.searchBar {
                    reloadSearchBarPlaceholder(searchBar, showPatchedOnly: showPatchedOnly)
                }
            }
            .onReceive(searchViewModel.$searchKeyword) { keyword in
                if appList.filter.searchKeyword != keyword {
                    appList.filter.searchKeyword = keyword
                }
            }
            .onReceive(searchViewModel.$searchScopeIndex) { index in
                let scope = Scope(rawValue: index) ?? .all
                if appList.activeScope != scope {
                    appList.activeScope = scope
                }
            }
            .introspect(.viewController, on: .iOS(.v14, .v15, .v16, .v17, .v18)) { viewController in
                viewController.navigationItem.hidesSearchBarWhenScrolling = !appList.isSelectorMode
                if searchViewModel.searchController == nil || viewController.navigationItem.searchController == nil {
                    let searchController = searchViewModel.searchController ?? {
                        let controller = UISearchController(searchResultsController: nil)
                        controller.searchResultsUpdater = searchViewModel
                        controller.obscuresBackgroundDuringPresentation = false
                        controller.hidesNavigationBarDuringPresentation = true
                        controller.automaticallyShowsScopeBar = false
                        if #available(iOS 16, *) {
                            controller.scopeBarActivation = .manual
                        }
                        setupSearchBar(searchController: controller)
                        return controller
                    }()
                    viewController.navigationItem.searchController = searchController
                    searchViewModel.searchController = searchController
                }
            }
    }

    var listView: some View {
        applyToolbar(to:
            List {
                if shouldShowTopSection {
                    topSection
                }

                favoritesSection

                if #available(iOS 15, *) {
                    if appList.activeScope == .all && shouldShowAdvertisement {
                        advertisementSection
                    }
                }

                appSections
            }
            .animation(.easeOut, value: combines(
                appList.isRebuildNeeded,
                appList.filter,
                appList.unsupportedCount,
                shouldShowAdvertisement,
                appList.favoriteBids
            ))
            .listStyle(.insetGrouped)
            .navigationTitle(appList.isSelectorMode ?
                NSLocalizedString("Select Application to Inject", comment: "") :
                NSLocalizedString("TrollFools", comment: "")
            )
            .navigationBarTitleDisplayMode((AppListModel.isLegacyDevice || appList.isSelectorMode) ? .inline : .automatic)
        )
    }

    @ViewBuilder
    private func applyToolbar<Content: View>(to view: Content) -> some View {
        if appList.isSelectorMode {
            view.toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(NSLocalizedString("Cancel", comment: "")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .principal) {
                    if let selectorURL = appList.selectorURL {
                        VStack(spacing: 1) {
                            Text(selectorURL.lastPathComponent)
                                .font(.headline)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(NSLocalizedString("Select Application to Inject", comment: ""))
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    patchedFilterButton
                }
            }
        } else {
            view.toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    AppIconMenuButton()
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    QuickInjectToolbarButton {
                        activeSheet = .autoInject(nil)
                    }

                    patchedFilterButton
                }
            }
        }
    }

    var patchedFilterButton: some View {
        Button {
            appList.filter.showPatchedOnly.toggle()
        } label: {
            if #available(iOS 15, *) {
                Image(systemName: appList.filter.showPatchedOnly
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
            } else {
                Image(systemName: appList.filter.showPatchedOnly
                    ? "line.horizontal.3.decrease.circle.fill"
                    : "line.horizontal.3.decrease.circle")
            }
        }
        .accessibilityLabel(NSLocalizedString("Show Patched Only", comment: ""))
    }

    var topSection: some View {
        Section {
            if shouldShowRebuildBanner {
                rebuildButton
                    .transition(.opacity)
            }
            if shouldShowUpgradeBanner {
                upgradeButton
                    .transition(.opacity)
            }
        } footer: {
            if !topSectionFooterText.isEmpty {
                paddedHeaderFooterText(topSectionFooterText)
                    .transition(.opacity)
            }
        }
        .id("TopSection")
    }

    var rebuildButton: some View {
        Button {
            appList.rebuildIconCache()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(NSLocalizedString("Rebuild Icon Cache", comment: ""))
                        .font(.headline)
                        .foregroundColor(.primary)

                    Text(NSLocalizedString("You need to rebuild the icon cache in TrollStore to apply changes.", comment: ""))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Image(systemName: "timelapse")
                    .font(.title)
                    .foregroundColor(.accentColor)
            }
            .padding(.vertical, 4)
        }
    }

    var upgradeButton: some View {
        Button {
            CheckUpdateManager.shared.executeUpgrade()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundColor(.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(String(format: NSLocalizedString("New version %@ available!", comment: ""), latestVersionString ?? ""))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)

                    Text(NSLocalizedString("Tap to download and install the update.", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    var favoritesSection: some View {
        if !appList.favoriteApps.isEmpty {
            Section {
                ForEach(appList.favoriteApps, id: \.bid) { app in
                    appNavigationLink(app)
                        .id("FavoriteApp-\(app.bid)")
                }
            } header: {
                paddedHeaderFooterText(
                    selectedIndex == "★"
                        ? "→ \(NSLocalizedString("Favorites", comment: ""))"
                        : NSLocalizedString("Favorites", comment: "")
                )
                .textCase(.none)
            }
            .id("AppSection-Favorites")
        }
    }

    @ViewBuilder
    var appSections: some View {
        if appList.activeScopeApps.isEmpty {
            emptyStateSection
        } else {
            ForEach(Array(appList.activeScopeApps.keys), id: \.self) { sectionKey in
                appSection(forKey: sectionKey)
            }
        }
    }

    var emptyStateSection: some View {
        Section {
            emptyStateContent
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        } footer: {
            if !appList.isSelectorMode && !appList.filter.isSearching {
                footer
            }
        }
        .id("AppSection-Empty")
    }

    @ViewBuilder
    var emptyStateContent: some View {
        if appList.isLoading && appList.allApplications.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                Text(NSLocalizedString("Loading Applications…", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        } else if appList.filter.isSearching {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.secondary)

                Text(NSLocalizedString("No Matching Applications", comment: ""))
                    .font(.headline)
                    .foregroundColor(.primary)

                Text(String(format: NSLocalizedString("No applications match “%@”.", comment: ""), appList.filter.searchKeyword))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    clearFilters()
                } label: {
                    Text(NSLocalizedString("Clear Filters", comment: ""))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(BorderlessButtonStyle())
                .padding(.top, 4)
            }
            .padding(.horizontal, 12)
        } else if appList.filter.showPatchedOnly {
            VStack(spacing: 10) {
                Image(systemName: "bandage")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.secondary)

                Text(NSLocalizedString("No Patched Applications", comment: ""))
                    .font(.headline)
                    .foregroundColor(.primary)

                Text(NSLocalizedString("No applications in this tab have injected plug-ins.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    appList.filter.showPatchedOnly = false
                } label: {
                    Text(NSLocalizedString("Show All", comment: ""))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(BorderlessButtonStyle())
                .padding(.top, 4)
            }
            .padding(.horizontal, 12)
        } else if appList.activeScope != .all {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.secondary)

                Text(NSLocalizedString("No Applications", comment: ""))
                    .font(.headline)
                    .foregroundColor(.primary)

                Text(String(format: NSLocalizedString("No eligible applications found in %@.", comment: ""), appList.activeScope.localizedName))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    switchToScope(.all)
                } label: {
                    Text(NSLocalizedString("Show All", comment: ""))
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.accentColor))
                }
                .buttonStyle(BorderlessButtonStyle())
                .padding(.top, 4)
            }
            .padding(.horizontal, 12)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.system(size: 32, weight: .light))
                    .foregroundColor(.secondary)

                Text(NSLocalizedString("No Applications", comment: ""))
                    .font(.headline)
                    .foregroundColor(.primary)
            }
            .padding(.horizontal, 12)
        }
    }

    @ViewBuilder
    func appNavigationLink(_ app: App) -> some View {
        let link = NavigationLink {
            if appList.isSelectorMode, let selectorURL = appList.selectorURL {
                InjectEntryView(app, urlList: [selectorURL])
            } else {
                OptionView(app)
            }
        } label: {
            if #available(iOS 16, *) {
                AppListCell(
                    app: app,
                    onQuickInject: { presentQuickInjectSheet(for: $0) },
                    onError: { presentOperationError($0) }
                )
            } else {
                AppListCell(
                    app: app,
                    onQuickInject: { presentQuickInjectSheet(for: $0) },
                    onError: { presentOperationError($0) }
                )
                .padding(.vertical, 4)
            }
        }

        if #available(iOS 15, *) {
            let isFav = appList.isFavorite(app.bid)
            link
                .swipeActions(edge: .trailing, allowsFullSwipe: appList.isSelectorMode) {
                    if !appList.isSelectorMode {
                        Button {
                            AutoInjectManager.shared.openApplication(bundleID: app.bid)
                        } label: {
                            Label(NSLocalizedString("Open App", comment: ""), systemImage: "arrow.up.forward.app")
                        }
                        .tint(.blue)
                    }

                    Button {
                        appList.toggleFavorite(app.bid)
                    } label: {
                        if isFav {
                            Label(NSLocalizedString("Remove from Favorites", comment: ""), systemImage: "star.slash")
                        } else {
                            Label(NSLocalizedString("Add to Favorites", comment: ""), systemImage: "star.fill")
                        }
                    }
                    .tint(isFav ? .gray : .orange)
                }
        } else {
            link
        }
    }

    private func presentQuickInjectSheet(for app: App) {
        activeSheet = .autoInject(app)
    }

    private func presentOperationError(_ error: Error) {
        operationError = OperationErrorAlert(message: error.localizedDescription)
    }

    private func clearFilters() {
        searchViewModel.clearSearch()
        appList.filter.reset()
    }

    private func switchToScope(_ scope: Scope) {
        let index = scope.rawValue
        applyScopeButtonIndex(index)
        if searchViewModel.searchScopeIndex != index {
            searchViewModel.searchScopeIndex = index
        }
        if appList.activeScope != scope {
            appList.activeScope = scope
        }
    }

    func appSection(forKey sectionKey: String) -> some View {
        Section {
            ForEach(appList.activeScopeApps[sectionKey] ?? [], id: \.bid) { app in
                appNavigationLink(app)
                    .id("App-\(app.bid)")
            }
        } header: {
            paddedHeaderFooterText(sectionKey == selectedIndex ? "→ \(sectionKey)" : sectionKey)
        } footer: {
            if sectionKey == appList.activeScopeApps.keys.last && !appList.isSelectorMode && !appList.filter.isSearching {
                footer
            }
        }
        .id("AppSection-\(sectionKey)")
    }

    @available(iOS 15.0, *)
    var advertisementSection: some View {
        Section {
            Button {
                UIApplication.shared.open(App.advertisementApp.url)
            } label: {
                if #available(iOS 16, *) {
                    AppListCell(app: App.advertisementApp)
                } else {
                    AppListCell(app: App.advertisementApp)
                        .padding(.vertical, 4)
                }
            }
            .foregroundColor(.primary)
            .contextMenu {
                Button {
                    isAdvertisementHidden = true
                } label: {
                    Label(NSLocalizedString("Hide", comment: ""), systemImage: "eye.slash")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    isAdvertisementHidden = true
                } label: {
                    Label(NSLocalizedString("Hide", comment: ""), systemImage: "eye.slash")
                }
                .tint(.red)
            }
        } header: {
            paddedHeaderFooterText(NSLocalizedString("Advertisement", comment: ""))
                .textCase(.none)
        } footer: {
            paddedHeaderFooterText(NSLocalizedString("Buy our paid products to support us if you like TrollFools!", comment: ""))
        }
        .id("AdsSection")
    }

    @ViewBuilder
    var footer: some View {
        if #available(iOS 16, *) {
            footerContent
                .padding(.vertical, 16)
        } else if #available(iOS 15, *) {
            footerContent
                .padding(.top, 10)
                .padding(.bottom, 16)
        } else {
            footerContent
                .padding(.all, 16)
        }
    }

    var footerContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(appString)
                .font(.footnote)

            Button {
                if let repoURL = URL(string: "https://github.com/Lessica/TrollFools") {
                    UIApplication.shared.open(repoURL)
                }
            } label: {
                Text(NSLocalizedString("Source Code", comment: ""))
                    .font(.footnote)
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if AutoInjectManager.shared.handleIncomingURL(url) {
            return
        }

        let ext = url.pathExtension.lowercased()
        guard url.isFileURL,
              ext == "dylib" || ext == "deb" || ext == "zip"
        else {
            return
        }

        AutoInjectManager.shared.captureBookmarks(for: [url])
        let urlIdent = URLIdentifiable(url: preprocessURL(url))

        if activeSheet != nil {
            pendingOpenedURL = urlIdent
            activeSheet = nil
            return
        }

        presentIncomingURL(urlIdent)
    }

    private func presentIncomingURL(_ urlIdent: URLIdentifiable) {
        let ext = urlIdent.url.pathExtension.lowercased()
        if !isWarningHidden && ext == "deb" {
            temporaryOpenedURL = urlIdent
            if #available(iOS 15, *) {
                isWarningPresented = true
            }
            return
        }

        activeSheet = .selector(urlIdent)
    }

    private func preprocessURL(_ url: URL) -> URL {
        let isInbox = url.path.contains("/Documents/Inbox/")
        guard isInbox else {
            return url
        }

        let ext = url.pathExtension
        let originalStem = url.deletingPathExtension().lastPathComponent
        let cleanedStem = Self.stripInboxDuplicateSuffix(from: originalStem)
        let targetFileName = ext.isEmpty ? cleanedStem : "\(cleanedStem).\(ext)"

        let stagingDirectory = InjectorV3.temporaryRoot
            .appendingPathComponent("OpenedFiles", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destinationURL = stagingDirectory.appendingPathComponent(targetFileName)

        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destinationURL)
            try? FileManager.default.removeItem(at: url)
            return destinationURL
        } catch {
            try? FileManager.default.removeItem(at: stagingDirectory)
            return url
        }
    }

    private static func stripInboxDuplicateSuffix(from stem: String) -> String {
        guard let separatorIndex = stem.lastIndex(where: { $0 == " " || $0 == "-" }) else {
            return stem
        }
        let prefix = String(stem[..<separatorIndex])
        let suffixStart = stem.index(after: separatorIndex)
        let suffix = String(stem[suffixStart...])

        guard !prefix.isEmpty,
              !suffix.isEmpty,
              suffix.count <= 3,
              suffix.first != "0",
              suffix.unicodeScalars.allSatisfy({ CharacterSet.decimalDigits.contains($0) }),
              let duplicateNumber = Int(suffix),
              duplicateNumber >= 2
        else {
            return stem
        }

        // Preserve legitimately versioned Debian/semver revisions such as "MyTweak_1.2.3-2".
        if stem[separatorIndex] == "-",
           prefix.range(of: #"\d+\.\d+$"#, options: .regularExpression) != nil
        {
            return stem
        }

        return prefix
    }

    private func setupSearchBar(searchController: UISearchController) {
        if let searchBarDelegate = searchController.searchBar.delegate, (searchBarDelegate as? NSObject) != searchViewModel {
            searchViewModel.forwardSearchBarDelegate = searchBarDelegate
        }

        searchController.searchBar.delegate = searchViewModel
        searchController.searchBar.showsScopeBar = true
        searchController.searchBar.scopeButtonTitles = Scope.allCases.map { $0.localizedShortName }
        let scopeIndex = appList.activeScope.rawValue
        if searchController.searchBar.selectedScopeButtonIndex != scopeIndex {
            searchController.searchBar.selectedScopeButtonIndex = scopeIndex
        }
        searchController.searchBar.autocapitalizationType = .none
        searchController.searchBar.autocorrectionType = .no

        reloadSearchBarPlaceholder(searchController.searchBar, showPatchedOnly: appList.filter.showPatchedOnly)
    }

    private static let scopeChangeFeedback = UISelectionFeedbackGenerator()

    /// Index the scope bar would land on after moving by `delta`, wrapping at both ends.
    /// A negative delta goes to the previous scope.
    private func scopeIndex(shiftingBy delta: Int) -> (index: Int, scope: Scope)? {
        let scopes = Scope.allCases
        let count = scopes.count
        guard count > 1, let current = scopes.firstIndex(of: appList.activeScope) else { return nil }
        let next = (current + delta % count + count) % count
        guard let scope = Scope(rawValue: next) else { return nil }
        return (next, scope)
    }

    /// Moves the scope bar by one segment, wrapping past either end.
    private func shiftScope(by delta: Int) {
        guard let next = scopeIndex(shiftingBy: delta) else { return }
        let feedback = Self.scopeChangeFeedback
        feedback.selectionChanged()
        feedback.prepare()
        applyScopeButtonIndex(next.index)
        if searchViewModel.searchScopeIndex != next.index {
            searchViewModel.searchScopeIndex = next.index
        }
        if appList.activeScope != next.scope {
            appList.activeScope = next.scope
        }
    }

    /// The navigation bar does not redraw while the list is tracking.
    /// Laying the scope control out here moves the highlight before the finger lifts.
    private func applyScopeButtonIndex(_ index: Int) {
        guard let searchBar = searchViewModel.searchController?.searchBar,
              searchBar.selectedScopeButtonIndex != index else { return }
        searchBar.selectedScopeButtonIndex = index
        searchBar.layoutIfNeeded()
    }

    private func reloadSearchBarPlaceholder(_ searchBar: UISearchBar, showPatchedOnly: Bool) {
        searchBar.placeholder = (showPatchedOnly
            ? NSLocalizedString("Search Patched…", comment: "")
            : NSLocalizedString("Search…", comment: ""))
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

struct URLIdentifiable: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

private struct SelectorAppListSheet: View {
    @StateObject private var selectorModel: AppListModel

    init(selectorURL: URL) {
        _selectorModel = StateObject(wrappedValue: AppListModel(selectorURL: selectorURL))
    }

    var body: some View {
        AppListView()
            .environmentObject(selectorModel)
    }
}

private struct AppIconMenuButton: View {
    @AppStorage(AppIconManager.storageKey) private var iconModeRaw: String = AppIconMode.auto.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var currentMode: AppIconMode {
        AppIconMode(rawValue: iconModeRaw) ?? .auto
    }

    var body: some View {
        Menu {
            ForEach(AppIconMode.allCases) { mode in
                Button {
                    iconModeRaw = mode.rawValue
                    AppIconManager.sync(mode: mode, colorScheme: colorScheme)
                } label: {
                    if currentMode == mode {
                        Label(mode.localizedTitle, systemImage: "checkmark")
                    } else {
                        Label(mode.localizedTitle, systemImage: mode.systemImage)
                    }
                }
            }
        } label: {
            Image(systemName: currentMode.systemImage)
        }
        .accessibilityLabel(NSLocalizedString("App Icon", comment: ""))
    }
}

private struct QuickInjectToolbarButton: View {
    let action: () -> Void
    @ObservedObject private var autoInjectManager = AutoInjectManager.shared

    private var isActive: Bool {
        autoInjectManager.isScanning || autoInjectManager.isInjecting
    }

    var body: some View {
        Button(action: action) {
            if isActive {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .scaleEffect(0.85)
            } else {
                Image(systemName: "bolt.circle")
            }
        }
        .accessibilityLabel(NSLocalizedString("Quick Inject", comment: ""))
    }
}

private struct AutoInjectRootBannerOverlay: View {
    @ObservedObject private var autoInjectManager = AutoInjectManager.shared

    var body: some View {
        Group {
            if autoInjectManager.presentedQuickInjectSheetCount == 0,
               let banner = autoInjectManager.activeBanner
            {
                AutoInjectStatusBannerView(
                    banner: banner,
                    onOpenTarget: {
                        autoInjectManager.openBannerTargetNow()
                    },
                    onCancelLaunch: {
                        autoInjectManager.cancelPendingLaunch()
                    },
                    onDismiss: {
                        autoInjectManager.dismissBanner()
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: autoInjectManager.activeBanner?.id)
    }
}

/// Horizontal scope swipe. Stays in `.possible` until the drag is far enough to
/// change scopes, then switches immediately and cancels that touch so the
/// full-width row does not also open.
private final class ScopeSwipeGestureRecognizer: UIGestureRecognizer {
    private(set) var translation: CGPoint = .zero
    private(set) var velocity: CGPoint = .zero

    private var trackedTouch: UITouch?
    private var startPoint: CGPoint = .zero
    private var startTimestamp: TimeInterval = 0
    private var previousPoint: CGPoint = .zero
    private var previousTimestamp: TimeInterval = 0
    private var startedInTrailingSwipeZone = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let touchCount = Self.activeTouchCount(in: event, fallback: touches.count)
        guard state == .possible, trackedTouch == nil, touches.count == 1, touchCount == 1,
              let touch = touches.first, let view else {
            failOrCancel()
            return
        }
        if let scrollView = view as? UIScrollView,
           ScopeSwipeAnchor.Coordinator.isShowingRowActions(scrollView) {
            state = .failed
            return
        }
        let localPoint = touch.location(in: view)
        if Self.leadingDistance(of: localPoint, in: view) < 28 {
            state = .failed
            return
        }
        startedInTrailingSwipeZone = Self.trailingDistance(of: localPoint, in: view) < 72
        // Measure in window coordinates so scrollView contentOffset changes
        // (deceleration, bounce, or list height changes) never corrupt translation.y.
        let point = touch.location(in: Self.coordinateView(for: view))
        trackedTouch = touch
        startPoint = point
        startTimestamp = touch.timestamp
        previousPoint = point
        previousTimestamp = touch.timestamp
        translation = .zero
        velocity = .zero
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch), let view else { return }
        if Self.activeTouchCount(in: event, fallback: touches.count) > 1 {
            failOrCancel()
            return
        }
        let point = touch.location(in: Self.coordinateView(for: view))
        if point != previousPoint {
            let dt = max(touch.timestamp - previousTimestamp, 1.0 / 120)
            velocity = CGPoint(
                x: (point.x - previousPoint.x) / CGFloat(dt),
                y: (point.y - previousPoint.y) / CGFloat(dt)
            )
            previousPoint = point
            previousTimestamp = touch.timestamp
        }
        translation = CGPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)

        switch state {
        case .possible:
            // Protect trailing-edge leftward swipes so cell swipe actions (Star / Open App)
            // open smoothly without conflicting with full-screen scope switching.
            if startedInTrailingSwipeZone {
                let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
                let draggingTowardLeading = isRTL ? translation.x > 2 : translation.x < -2
                if draggingTowardLeading {
                    state = .failed
                    return
                }
            }
            // A clearly vertical drag belongs to the list. Allow a slight thumb arc
            // on quick consecutive horizontal swipes before giving up.
            if abs(translation.y) > 20, abs(translation.y) > abs(translation.x) * 1.25 {
                state = .failed
                return
            }
            guard Self.qualifies(translation: translation, velocity: velocity) else { return }
            state = .began
        case .began, .changed:
            state = .changed
        default:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        if let view {
            let point = touch.location(in: Self.coordinateView(for: view))
            translation = CGPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)
            if point != previousPoint {
                let dt = max(touch.timestamp - previousTimestamp, 1.0 / 120)
                velocity = CGPoint(
                    x: (point.x - previousPoint.x) / CGFloat(dt),
                    y: (point.y - previousPoint.y) / CGFloat(dt)
                )
            } else if velocity == .zero {
                let totalDt = max(touch.timestamp - startTimestamp, 1.0 / 120)
                velocity = CGPoint(
                    x: translation.x / CGFloat(totalDt),
                    y: translation.y / CGFloat(totalDt)
                )
            }
        }
        if state == .began || state == .changed {
            state = .ended
        } else if state == .possible, Self.qualifies(translation: translation, velocity: velocity) {
            // The last sample can cross the threshold only as the finger lifts.
            state = .ended
        } else {
            state = .failed
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        failOrCancel()
    }

    override func reset() {
        super.reset()
        trackedTouch = nil
        translation = .zero
        velocity = .zero
        startPoint = .zero
        startTimestamp = 0
        previousPoint = .zero
        previousTimestamp = 0
        startedInTrailingSwipeZone = false
    }

    /// The list pan must not block a scope swipe, and a scope swipe must not block scrolling.
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        Self.shouldCancelRowTap(preventedGestureRecognizer)
            || Self.isSwipeActionGesture(preventedGestureRecognizer)
    }

    /// Same threshold the scope change uses. Recognition cancels the row touch,
    /// so this must not succeed for a drag that is still only a tap.
    fileprivate static func qualifies(translation: CGPoint, velocity: CGPoint) -> Bool {
        let horizontal = abs(translation.x) > abs(translation.y) * 1.25
        let distanceReached = abs(translation.x) > 32
        let flickReached = abs(translation.x) > 16
            && abs(velocity.x) > 380
            && abs(velocity.x) > abs(velocity.y)
        return horizontal && (distanceReached || flickReached)
    }

    fileprivate static func shouldCancelRowTap(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer is UITapGestureRecognizer { return true }
        let typeName = NSStringFromClass(type(of: recognizer))
        return typeName.contains("Tap") || typeName.contains("Click")
    }

    fileprivate static func isSwipeActionGesture(_ recognizer: UIGestureRecognizer) -> Bool {
        let typeName = NSStringFromClass(type(of: recognizer))
        return typeName.contains("SwipeAction")
    }

    private func failOrCancel() {
        if state == .began || state == .changed {
            state = .cancelled
        } else if state == .possible {
            state = .failed
        }
    }

    private static func coordinateView(for view: UIView) -> UIView {
        view.window ?? view.superview ?? view
    }

    private static func activeTouchCount(in event: UIEvent, fallback: Int) -> Int {
        guard let allTouches = event.allTouches else { return fallback }
        return allTouches.reduce(into: 0) { count, touch in
            if touch.phase != .ended && touch.phase != .cancelled {
                count += 1
            }
        }
    }

    private static func leadingDistance(of point: CGPoint, in view: UIView) -> CGFloat {
        let localX = point.x - view.bounds.minX
        return view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? view.bounds.width - localX
            : localX
    }

    private static func trailingDistance(of point: CGPoint, in view: UIView) -> CGFloat {
        let localX = point.x - view.bounds.minX
        return view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? localX
            : view.bounds.width - localX
    }
}

/// Attaches a horizontal pan to the app list so a swipe anywhere on the list
/// changes the scope bar. Vertical scrolling and row swipe actions stay intact.
private struct ScopeSwipeAnchor: UIViewRepresentable {
    var onShift: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.onShift = onShift
        uiView.coordinator = context.coordinator
        uiView.attachIfPossible()
    }

    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            attachIfPossible()
            DispatchQueue.main.async { [weak self] in
                self?.attachIfPossible()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfPossible()
        }

        func attachIfPossible() {
            guard window != nil else { return }
            coordinator?.attach(from: self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onShift: ((Int) -> Void)?

        private weak var scrollView: UIScrollView?
        private var pan: ScopeSwipeGestureRecognizer?
        private var lockedOffsetY: CGFloat?
        private var lockedHorizontal = false
        private var gaveUp = false
        private var didShift = false
        private var locateAttempts = 0
        private var savedAllowsSelection: Bool?

        deinit {
            restoreRowActivation()
            if let pan {
                pan.view?.removeGestureRecognizer(pan)
            }
        }

        func attach(from anchor: UIView) {
            if let scrollView, pan?.view === scrollView {
                return
            }
            if scrollView != nil, pan?.view == nil {
                self.scrollView = nil
                locateAttempts = 0
            }
            // Ignore passes that happen before the list column has a real size.
            guard anchor.bounds.height > 120 else { return }
            guard locateAttempts < 30 else { return }
            locateAttempts += 1
            guard let scrollView = Self.locateListScrollView(from: anchor) else { return }
            install(on: scrollView)
        }

        private func install(on scrollView: UIScrollView) {
            if let existing = scrollView.gestureRecognizers?.first(where: { $0.name == Self.gestureName }),
               existing !== pan {
                scrollView.removeGestureRecognizer(existing)
            }
            if pan?.view === scrollView {
                self.scrollView = scrollView
                return
            }
            restoreRowActivation()
            let pan = ScopeSwipeGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.name = Self.gestureName
            pan.delegate = self
            // Claim the touch only after the recognizer decides this is a scope swipe.
            // Until then the row still receives the touch, so a tap can open the app.
            pan.cancelsTouchesInView = true
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = true
            scrollView.addGestureRecognizer(pan)
            self.pan = pan
            self.scrollView = scrollView
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? ScopeSwipeGestureRecognizer else { return false }
            if let scrollView = pan.view as? UIScrollView, Self.isShowingRowActions(scrollView) {
                return false
            }
            return ScopeSwipeGestureRecognizer.qualifies(translation: pan.translation, velocity: pan.velocity)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer === scrollView?.panGestureRecognizer
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Row taps and cell swipe actions wait for this recognizer.
            // On a trailing-edge leftward drag, this recognizer fails immediately so
            // cell swipe actions open smoothly; anywhere else, scope swipe wins cleanly.
            ScopeSwipeGestureRecognizer.shouldCancelRowTap(otherGestureRecognizer)
                || ScopeSwipeGestureRecognizer.isSwipeActionGesture(otherGestureRecognizer)
        }

        @objc private func handlePan(_ pan: ScopeSwipeGestureRecognizer) {
            guard let scrollView = pan.view as? UIScrollView else { return }
            switch pan.state {
            case .began:
                if Self.isShowingRowActions(scrollView) {
                    gaveUp = true
                    return
                }
                let offsetY = scrollView.contentOffset.y
                lockedOffsetY = offsetY
                lockedHorizontal = true
                gaveUp = false
                // Cancel the list's pan gesture so lifting the finger after a
                // horizontal swipe never leaves the scroll view decelerating into
                // the next consecutive swipe.
                cancelScrollPan(on: scrollView, lockingOffsetY: offsetY)
                // Switch as soon as the drag qualifies. Waiting for the finger
                // to lift is what made the scope bar feel late.
                shiftScopeIfNeeded(pan, in: scrollView)
                suppressRowActivation(on: scrollView)
            case .changed:
                guard lockedHorizontal, !gaveUp else { return }
                if !didShift,
                   let lockedOffsetY,
                   abs(scrollView.contentOffset.y - lockedOffsetY) > 0.5 {
                    scrollView.contentOffset.y = lockedOffsetY
                }
            case .ended:
                if gaveUp || Self.isShowingRowActions(scrollView) {
                    finishScopePan()
                    return
                }
                if lockedOffsetY == nil {
                    cancelScrollPan(on: scrollView, lockingOffsetY: scrollView.contentOffset.y)
                    suppressRowActivation(on: scrollView)
                }
                shiftScopeIfNeeded(pan, in: scrollView)
                finishScopePan()
            default:
                finishScopePan()
            }
        }

        private func cancelScrollPan(on scrollView: UIScrollView, lockingOffsetY offsetY: CGFloat) {
            let scrollPan = scrollView.panGestureRecognizer
            if scrollPan.isEnabled {
                scrollPan.isEnabled = false
                scrollPan.isEnabled = true
            }
            let minY = -scrollView.adjustedContentInset.top
            let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
            let clampedY = min(max(offsetY, minY), maxY)
            var offset = scrollView.contentOffset
            if abs(offset.y - clampedY) > 0.5 || scrollView.isDecelerating {
                offset.y = clampedY
                scrollView.setContentOffset(offset, animated: false)
            }
        }

        private func shiftScopeIfNeeded(_ pan: ScopeSwipeGestureRecognizer, in scrollView: UIScrollView) {
            guard !didShift, !gaveUp else { return }
            guard abs(pan.translation.x) > abs(pan.translation.y) else { return }
            guard !Self.isShowingRowActions(scrollView) else { return }
            didShift = true
            let isRTL = scrollView.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let forward = isRTL ? pan.translation.x > 0 : pan.translation.x < 0
            onShift?(forward ? 1 : -1)
        }

        private func finishScopePan() {
            lockedOffsetY = nil
            lockedHorizontal = false
            gaveUp = false
            didShift = false
            scheduleRestoreRowActivation()
        }

        /// The row is full width, so a horizontal swipe still ends inside it.
        /// Drop highlight, selection, and any tap recognizer before the finger lifts.
        private func suppressRowActivation(on scrollView: UIScrollView) {
            if savedAllowsSelection == nil {
                if let tableView = scrollView as? UITableView {
                    savedAllowsSelection = tableView.allowsSelection
                    tableView.allowsSelection = false
                } else if let collectionView = scrollView as? UICollectionView {
                    savedAllowsSelection = collectionView.allowsSelection
                    collectionView.allowsSelection = false
                }
            }
            silenceTaps(on: scrollView)
            let cells: [UIView]
            if let tableView = scrollView as? UITableView {
                cells = tableView.visibleCells
            } else if let collectionView = scrollView as? UICollectionView {
                cells = collectionView.visibleCells
            } else {
                return
            }
            for cell in cells {
                silenceView(cell, depth: 0)
            }
        }

        private func silenceTaps(on view: UIView) {
            guard let recognizers = view.gestureRecognizers else { return }
            for recognizer in recognizers where recognizer !== pan
                && ScopeSwipeGestureRecognizer.shouldCancelRowTap(recognizer) {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }

        private func silenceView(_ view: UIView, depth: Int) {
            if let tableCell = view as? UITableViewCell, tableCell.isHighlighted {
                tableCell.setHighlighted(false, animated: false)
            }
            if let collectionCell = view as? UICollectionViewCell, collectionCell.isHighlighted {
                collectionCell.isHighlighted = false
            }
            if let control = view as? UIControl {
                control.isHighlighted = false
                if control.isTracking {
                    control.cancelTracking(with: nil)
                }
            }
            silenceButtonGestures(on: view)
            guard depth < 16 else { return }
            for subview in view.subviews {
                silenceView(subview, depth: depth + 1)
            }
        }

        /// SwiftUI row actions are not always `UITapGestureRecognizer`. Fail whatever
        /// is still tracking inside the cell, and leave scrolling and swipe actions alone.
        private func silenceButtonGestures(on view: UIView) {
            guard let recognizers = view.gestureRecognizers else { return }
            for recognizer in recognizers where shouldSilenceDuringSwipe(recognizer) {
                recognizer.isEnabled = false
                recognizer.isEnabled = true
            }
        }

        private func shouldSilenceDuringSwipe(_ recognizer: UIGestureRecognizer) -> Bool {
            if recognizer === pan { return false }
            if recognizer is UIPanGestureRecognizer
                || recognizer is UILongPressGestureRecognizer
                || recognizer is UIScreenEdgePanGestureRecognizer
                || recognizer is UIPinchGestureRecognizer
                || recognizer is UIRotationGestureRecognizer {
                return false
            }
            let typeName = NSStringFromClass(type(of: recognizer))
            if typeName.contains("SwipeAction") || typeName.contains("LongPress")
                || typeName.contains("Hover") || typeName.contains("Scroll")
                || typeName.contains("Pan") || typeName.contains("Drag") {
                return false
            }
            switch recognizer.state {
            case .possible, .began, .changed:
                return true
            default:
                return false
            }
        }

        private func scheduleRestoreRowActivation() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let state = self.pan?.state
                guard state != .began, state != .changed else { return }
                self.restoreRowActivation()
            }
        }

        private func restoreRowActivation() {
            guard let allows = savedAllowsSelection else { return }
            savedAllowsSelection = nil
            if let tableView = scrollView as? UITableView {
                tableView.allowsSelection = allows
            } else if let collectionView = scrollView as? UICollectionView {
                collectionView.allowsSelection = allows
            }
        }

        private static let gestureName = "trollfools.scopeSwipe"

        private static func locateListScrollView(from anchor: UIView) -> UIScrollView? {
            var current: UIView? = anchor.superview
            var level = 0
            while let view = current, level < 12 {
                if let list = listScrollView(view), list.bounds.height > 120 {
                    return list
                }
                current = view.superview
                level += 1
            }

            var responder: UIResponder? = anchor
            while let current = responder {
                if let viewController = current as? UIViewController {
                    var best: UIScrollView?
                    largestList(in: viewController.view, excluding: anchor, depth: 0, best: &best)
                    return best
                }
                responder = current.next
            }
            return nil
        }

        private static func listScrollView(_ view: UIView) -> UIScrollView? {
            if view is UITableView || view is UICollectionView {
                return view as? UIScrollView
            }
            return nil
        }

        private static func largestList(in view: UIView, excluding: UIView, depth: Int, best: inout UIScrollView?) {
            if view !== excluding,
               let scrollView = listScrollView(view),
               scrollView.bounds.height > 120,
               scrollView.bounds.height > (best?.bounds.height ?? 0) {
                best = scrollView
            }
            guard depth < 16 else { return }
            for subview in view.subviews {
                largestList(in: subview, excluding: excluding, depth: depth + 1, best: &best)
            }
        }

        fileprivate static func isShowingRowActions(_ scrollView: UIScrollView) -> Bool {
            // On iOS 16+, UISwipeActionPullView is attached to the UICollectionView/UITableView
            // only while row swipe actions are actively revealed.
            for subview in scrollView.subviews where !subview.isHidden && subview.alpha > 0.01 && subview.bounds.width > 1 {
                if NSStringFromClass(type(of: subview)).contains("SwipeAction") {
                    return true
                }
            }

            let cells: [UIView]
            if let tableView = scrollView as? UITableView {
                cells = tableView.visibleCells
            } else if let collectionView = scrollView as? UICollectionView {
                cells = collectionView.visibleCells
            } else {
                return false
            }
            return cells.contains(where: cellIsRevealingSwipeAction)
        }

        private static func cellIsRevealingSwipeAction(_ cell: UIView) -> Bool {
            if let tableCell = cell as? UITableViewCell, tableCell.showingDeleteConfirmation {
                return true
            }
            return subtreeContainsSwipeAction(cell, depth: 0)
        }

        private static func subtreeContainsSwipeAction(_ view: UIView, depth: Int) -> Bool {
            if depth > 8 { return false }
            if !view.isHidden && view.alpha > 0.01 && NSStringFromClass(type(of: view)).contains("SwipeAction") {
                return true
            }
            for subview in view.subviews {
                if subtreeContainsSwipeAction(subview, depth: depth + 1) { return true }
            }
            return false
        }
    }
}
