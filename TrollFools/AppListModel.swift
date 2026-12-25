//
//  AppListModel.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import notify
import Combine
import OrderedCollections
import SwiftUI

final class AppListModel: ObservableObject {
    enum Scope: Int, CaseIterable {
        case all
        case user
        case troll
        case system

        var localizedShortName: String {
            switch self {
            case .all:
                NSLocalizedString("All", comment: "")
            case .user:
                NSLocalizedString("User", comment: "")
            case .troll:
                NSLocalizedString("TrollStore", comment: "")
            case .system:
                NSLocalizedString("System", comment: "")
            }
        }

        var localizedName: String {
            switch self {
            case .all:
                NSLocalizedString("All Applications", comment: "")
            case .user:
                NSLocalizedString("User Applications", comment: "")
            case .troll:
                NSLocalizedString("TrollStore Applications", comment: "")
            case .system:
                NSLocalizedString("Injectable System Applications", comment: "")
            }
        }
    }

    static let isLegacyDevice: Bool = { UIScreen.main.fixedCoordinateSpace.bounds.height <= 736.0 }()
    static let hasTrollStore: Bool = {
        guard let proxy = LSApplicationProxy(forIdentifier: Constants.trollStoreIdentifier) else {
            return false
        }
        return proxy.isInstalled() && proxy.bundleURL() != nil
    }()

    private var _allApplications: [App] = []
    var allApplications: [App] { _allApplications }

    func application(for bid: String) -> App? {
        _allApplications.first { $0.bid == bid }
    }

    let selectorURL: URL?
    var isSelectorMode: Bool { selectorURL != nil }

    @Published var filter = FilterOptions()
    @Published var activeScope: Scope = .all
    @Published var activeScopeApps: OrderedDictionary<String, [App]> = [:]
    @Published private(set) var favoriteBids: [String] = []
    @Published private(set) var favoriteApps: [App] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var isFilzaInstalled: Bool = false

    @Published var unsupportedCount: Int = 0
    @Published var isRebuildNeeded: Bool = false

    private static let favoriteBidsStorageKey = "FavoriteAppBids"
    private static let favoritesDidChangeNotification = Notification.Name("TrollFools.FavoriteAppBidsDidChange")

    private let filzaURL = URL(string: "filza://view")
    private let fetchQueue = DispatchQueue(label: "wiki.qaq.TrollFools.appList.fetch", qos: .userInitiated)

    private var favoriteBidSet: Set<String> = []
    private var lastScopedApplications: [App] = []
    private var reloadGeneration: UInt64 = 0
    private var pendingReloadCompletions: [() -> Void] = []

    private let applicationChanged = PassthroughSubject<Void, Never>()
    private var cancellables = Set<AnyCancellable>()
    private var darwinNotifyToken: Int32 = NOTIFY_TOKEN_INVALID
    private var isFilterScheduled = false

    init(selectorURL: URL? = nil) {
        self.selectorURL = selectorURL
        App.refreshDisplayScale()
        let storedFavorites = UserDefaults.standard.stringArray(forKey: Self.favoriteBidsStorageKey) ?? []
        self.favoriteBids = storedFavorites
        self.favoriteBidSet = Set(storedFavorites)
        refreshFilzaAvailability()
        reload()

        // Scope changes used to share the search-field throttle, so the scope bar
        // waited half a second. Refresh on the next common-mode turn instead:
        // that still runs while the list is tracking, and it stays off the
        // highlight's current turn.
        $activeScope
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePerformFilter()
            }
            .store(in: &cancellables)

        // Patched-only toggle applies immediately with zero debounce lag.
        // Defer to the next common-mode run-loop turn because `@Published` emits in
        // `willSet` before `self.filter` is mutated (and this coalesces with `reset()`).
        $filter
            .map(\.showPatchedOnly)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.schedulePerformFilter()
            }
            .store(in: &cancellables)

        // Search keyword debounces typing (180ms) while clearing to empty immediately.
        // Uses `schedulePerformFilter()` so synchronous `Just("")` emissions do not
        // read the pre-mutation `self.filter.searchKeyword` inside `@Published`'s `willSet`.
        $filter
            .map(\.searchKeyword)
            .removeDuplicates()
            .dropFirst()
            .map { keyword -> AnyPublisher<String, Never> in
                if keyword.isEmpty {
                    return Just(keyword).eraseToAnyPublisher()
                }
                return Just(keyword)
                    .delay(for: .milliseconds(180), scheduler: DispatchQueue.main)
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink { [weak self] _ in
                self?.schedulePerformFilter()
            }
            .store(in: &cancellables)

        applicationChanged
            .debounce(for: .seconds(1.0), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.reload(silent: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: Self.favoritesDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, (notification.object as AnyObject?) !== self else { return }
                self.syncFavoritesFromStorage(shouldUpdateFiltered: true)
            }
            .store(in: &cancellables)

        // Uses notify_register_dispatch instead of CFNotificationCenterAddObserver to avoid
        // Unmanaged pointer management. Unlike CFNotificationCenterAddObserver with .coalesce,
        // notify_register_dispatch may deliver queued notifications individually upon app resume,
        // but the .throttle(for: 0.5, ...) on applicationChanged already coalesces rapid bursts.
        notify_register_dispatch("com.apple.LaunchServices.ApplicationsChanged", &darwinNotifyToken, .main) { [weak self] _ in
            self?.applicationChanged.send()
        }
    }

    deinit {
        if darwinNotifyToken != NOTIFY_TOKEN_INVALID {
            notify_cancel(darwinNotifyToken)
        }
        let remainingCompletions = pendingReloadCompletions
        pendingReloadCompletions.removeAll()
        if !remainingCompletions.isEmpty {
            DispatchQueue.main.async {
                remainingCompletions.forEach { $0() }
            }
        }
    }

    func reload(
        resetRebuildNeeded: Bool = false,
        silent: Bool = false,
        completion: (() -> Void)? = nil
    ) {
        let startReload = { [weak self] in
            guard let self else {
                completion?()
                return
            }

            App.refreshDisplayScale()
            self.refreshFilzaAvailability()
            if !silent {
                self.syncFavoritesFromStorage(shouldUpdateFiltered: false)
            }
            if resetRebuildNeeded && self.isRebuildNeeded {
                self.isRebuildNeeded = false
            }

            self.reloadGeneration &+= 1
            let generation = self.reloadGeneration
            let shouldShowLoading = !silent && self._allApplications.isEmpty
            if shouldShowLoading && !self.isLoading {
                self.isLoading = true
            }
            if let completion {
                self.pendingReloadCompletions.append(completion)
            }

            let existingByBid = Dictionary(
                uniqueKeysWithValues: self._allApplications.map { ($0.bid, $0) }
            )

            self.fetchQueue.async { [weak self] in
                var fetchedUnsupportedCount = 0
                let fetchedApplications = Self.fetchApplications(&fetchedUnsupportedCount)

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    guard self.reloadGeneration == generation else { return }

                    let completions = self.pendingReloadCompletions
                    self.pendingReloadCompletions.removeAll()

                    // Reuse unchanged App instances so background LaunchServices notifications
                    // never flash, re-render, or reset scroll position when nothing changed.
                    var didChange = (self.unsupportedCount != fetchedUnsupportedCount)
                        || (self._allApplications.count != fetchedApplications.count)
                    var mergedApplications: [App] = []
                    mergedApplications.reserveCapacity(fetchedApplications.count)

                    for fetched in fetchedApplications {
                        if let existing = existingByBid[fetched.bid],
                           existing.name == fetched.name,
                           existing.type == fetched.type,
                           existing.teamID == fetched.teamID,
                           existing.url == fetched.url,
                           existing.version == fetched.version,
                           existing.isInjected == fetched.isInjected,
                           existing.hasPersistedAssets == fetched.hasPersistedAssets,
                           existing.isDetached == fetched.isDetached
                        {
                            mergedApplications.append(existing)
                        } else {
                            fetched.appList = self
                            mergedApplications.append(fetched)
                            didChange = true
                        }
                    }

                    if !didChange {
                        // Verify ordering didn't change
                        for (oldApp, newApp) in zip(self._allApplications, mergedApplications) where oldApp.bid != newApp.bid {
                            didChange = true
                            break
                        }
                    }

                    if self.isLoading {
                        self.isLoading = false
                    }

                    if didChange || !silent || self._allApplications.isEmpty {
                        self._allApplications = mergedApplications
                        if self.unsupportedCount != fetchedUnsupportedCount {
                            self.unsupportedCount = fetchedUnsupportedCount
                        }
                        self.performFilter()
                        App.prewarmIcons(for: mergedApplications)
                    }

                    completions.forEach { $0() }
                }
            }
        }

        if Thread.isMainThread {
            startReload()
        } else {
            DispatchQueue.main.async(execute: startReload)
        }
    }

    @available(iOS 15, *)
    func reloadAsync(resetRebuildNeeded: Bool = false) async {
        await withCheckedContinuation { continuation in
            reload(resetRebuildNeeded: resetRebuildNeeded) {
                continuation.resume()
            }
        }
    }

    private func refreshFilzaAvailability() {
        let installed = filzaURL.map { UIApplication.shared.canOpenURL($0) } ?? false
        if isFilzaInstalled != installed {
            isFilzaInstalled = installed
        }
    }

    private func syncFavoritesFromStorage(shouldUpdateFiltered: Bool) {
        let stored = UserDefaults.standard.stringArray(forKey: Self.favoriteBidsStorageKey) ?? []
        if stored != favoriteBids {
            favoriteBids = stored
            favoriteBidSet = Set(stored)
            if shouldUpdateFiltered {
                rebuildFavoriteApps()
            }
        }
    }

    private func rebuildFavoriteApps() {
        guard !favoriteBids.isEmpty, !lastScopedApplications.isEmpty else {
            if !favoriteApps.isEmpty {
                favoriteApps = []
            }
            return
        }
        let appByBid = Dictionary(
            lastScopedApplications.map { ($0.bid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        favoriteApps = favoriteBids.compactMap { appByBid[$0] }
    }

    /// Coalesces scope-driven rebuilds onto the common run-loop modes.
    /// `DispatchQueue.main` does not drain during scroll tracking, which held
    /// the new scope until the finger lifted.
    private func schedulePerformFilter() {
        guard !isFilterScheduled else { return }
        isFilterScheduled = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self else { return }
            self.isFilterScheduled = false
            self.performFilter()
        }
    }

    func performFilter() {
        var filteredApplications = _allApplications

        if !filter.searchKeyword.isEmpty {
            let keyword = filter.searchKeyword
            let compactedKeyword = keyword.components(separatedBy: .whitespaces).joined()
            filteredApplications = filteredApplications.filter {
                $0.name.localizedCaseInsensitiveContains(keyword)
                    || $0.bid.localizedCaseInsensitiveContains(keyword)
                    || $0.latinName.localizedCaseInsensitiveContains(compactedKeyword)
            }
        }

        if filter.showPatchedOnly {
            filteredApplications = filteredApplications.filter { $0.isInjected || $0.hasPersistedAssets }
        }

        let scopedApplications: [App]
        switch activeScope {
        case .all:
            scopedApplications = filteredApplications
        case .user:
            scopedApplications = filteredApplications.filter { $0.isUser }
        case .troll:
            scopedApplications = filteredApplications.filter { $0.isFromTroll }
        case .system:
            scopedApplications = filteredApplications.filter { $0.isFromApple }
        }

        lastScopedApplications = scopedApplications
        activeScopeApps = Self.groupedAppList(scopedApplications)
        rebuildFavoriteApps()
    }

    func isFavorite(_ bid: String) -> Bool {
        favoriteBidSet.contains(bid)
    }

    func toggleFavorite(_ bid: String) {
        if favoriteBidSet.contains(bid) {
            favoriteBidSet.remove(bid)
            favoriteBids.removeAll { $0 == bid }
        } else {
            favoriteBidSet.insert(bid)
            favoriteBids.insert(bid, at: 0)
        }
        UserDefaults.standard.set(favoriteBids, forKey: Self.favoriteBidsStorageKey)
        rebuildFavoriteApps()
        NotificationCenter.default.post(name: Self.favoritesDidChangeNotification, object: self)
    }

    private static func fetchApplications(_ unsupportedCount: inout Int) -> [App] {
        var skippedUnsupported = 0
        let eligibleApps: [App] = LSApplicationWorkspace.default()
            .allApplications()
            .compactMap { proxy in
                guard let id = proxy.applicationIdentifier(),
                      let url = proxy.bundleURL(),
                      let teamID = proxy.teamID(),
                      let appType = proxy.applicationType(),
                      let localizedName = proxy.localizedName()
                else {
                    return nil
                }

                guard id != Constants.gAppIdentifier
                    && !id.hasPrefix("wiki.qaq.")
                    && !id.hasPrefix("com.82flex.")
                    && !id.hasPrefix("ch.xxtou.") else {
                    return nil
                }

                let isUser = appType == "User"
                let isFromApple = id.hasPrefix("com.apple.")
                if isUser && isFromApple {
                    return nil
                }

                guard url.path.contains("/var/containers/Bundle/Application/") else {
                    return nil
                }

                if isUser && !InjectorV3.main.checkIsEligibleAppBundle(url) {
                    skippedUnsupported += 1
                    return nil
                }

                let shortVersionString: String? = proxy.shortVersionString()
                return App(
                    bid: id,
                    name: localizedName,
                    type: appType,
                    teamID: teamID,
                    url: url,
                    version: shortVersionString
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        unsupportedCount = skippedUnsupported
        return eligibleApps
    }
}

extension AppListModel {
    func openInFilza(_ url: URL) {
        guard let filzaURL else {
            return
        }

        let fileURL: URL
        if #available(iOS 16, *) {
            fileURL = filzaURL.appending(path: url.path)
        } else {
            guard let encodedPath = url.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let constructed = URL(string: filzaURL.absoluteString + encodedPath)
            else {
                return
            }
            fileURL = constructed
        }

        UIApplication.shared.open(fileURL)
    }

    func rebuildIconCache() {
        isRebuildNeeded = false
        // Sadly, we can't call `trollstorehelper` directly because only TrollStore can launch it without error.
        DispatchQueue.global(qos: .userInitiated).async {
            LSApplicationWorkspace.default().openApplication(withBundleID: Constants.trollStoreIdentifier)
        }
    }
}

extension AppListModel {
    static let allowedCharacters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ#"
    private static let allowedCharacterSet = CharacterSet(charactersIn: allowedCharacters)

    static func allowsSectionKey(_ scalar: UnicodeScalar) -> Bool {
        allowedCharacterSet.contains(scalar)
    }

    private static func groupedAppList(_ apps: [App]) -> OrderedDictionary<String, [App]> {
        var groupedApps = OrderedDictionary<String, [App]>()

        for app in apps {
            let key = app.sectionKey

            if groupedApps[key] == nil {
                groupedApps[key] = []
            }

            groupedApps[key]?.append(app)
        }

        groupedApps.sort { app1, app2 in
            if let c1 = app1.key.first,
               let c2 = app2.key.first,
               let idx1 = allowedCharacters.firstIndex(of: c1),
               let idx2 = allowedCharacters.firstIndex(of: c2)
            {
                return idx1 < idx2
            }
            return app1.key < app2.key
        }

        return groupedApps
    }
}
