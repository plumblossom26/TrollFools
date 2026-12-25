//
//  EjectListModel.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import Combine
import SwiftUI

final class EjectListModel: ObservableObject {
    let app: App
    private(set) var injectedPlugIns: [InjectedPlugIn] = []

    @Published var filter = FilterOptions()
    @Published var filteredPlugIns: [InjectedPlugIn] = []

    @Published var isOkToEnableAll = false
    @Published var isOkToDisableAll = false

    private var cancellables = Set<AnyCancellable>()

    init(_ app: App) {
        self.app = app
        reload()

        $filter
            .dropFirst()
            .throttle(for: 0.3, scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] filter in
                self?.performFilter(using: filter)
            }
            .store(in: &cancellables)
    }

    func reload() {
        let lastUsedDates = InjectorV3.lastUsedDates(bid: app.bid)

        var plugIns = [InjectedPlugIn]()
        plugIns += InjectorV3.main.injectedAssetURLsInBundle(app.url)
            .map { InjectedPlugIn(url: $0, isEnabled: true, lastUsedAt: lastUsedDates[$0.lastPathComponent]) }

        let enabledNames = Set(plugIns.map { $0.url.lastPathComponent })
        plugIns += InjectorV3.main.persistedAssetURLs(bid: app.bid)
            .filter { !enabledNames.contains($0.lastPathComponent) }
            .map { InjectedPlugIn(url: $0, isEnabled: false, lastUsedAt: lastUsedDates[$0.lastPathComponent]) }

        injectedPlugIns = plugIns
            .sorted { lhs, rhs in
                if lhs.isEnabled != rhs.isEnabled {
                    return lhs.isEnabled && !rhs.isEnabled
                }
                if lhs.lastUsedAt != rhs.lastUsedAt {
                    return lhs.lastUsedAt > rhs.lastUsedAt
                }
                return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
            }

        let currentlyEnabledNames = injectedPlugIns
            .filter(\.isEnabled)
            .map { $0.url.lastPathComponent }
        // An app update turns every plug-in off without a user action. Union keeps
        // the previous enabled set so Quick Restore can put those back.
        if !currentlyEnabledNames.isEmpty {
            InjectorV3.unionLastEnabledPlugInNames(currentlyEnabledNames, bid: app.bid)
        }

        performFilter()
    }

    func performFilter(using overrideFilter: FilterOptions? = nil) {
        let activeFilter = overrideFilter ?? filter
        var filteredPlugIns = injectedPlugIns

        if !activeFilter.searchKeyword.isEmpty {
            filteredPlugIns = filteredPlugIns.filter {
                $0.url.lastPathComponent.localizedCaseInsensitiveContains(activeFilter.searchKeyword)
            }
        }

        self.filteredPlugIns = filteredPlugIns
        isOkToEnableAll = filteredPlugIns.contains { !$0.isEnabled }
        isOkToDisableAll = filteredPlugIns.contains { $0.isEnabled }
    }
}
