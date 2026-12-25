//
//  AppListSearchModel.swift
//  TrollFools
//
//  Created by 82Flex on 3/8/25.
//

import Combine
import UIKit

@propertyWrapper
final class SearchValueSubject<Value: Equatable> {
    private var value: Value
    private let subject = PassthroughSubject<Value, Never>()

    var wrappedValue: Value {
        get { value }
        set {
            guard newValue != value else { return }
            value = newValue
            subject.send(newValue)
        }
    }

    var projectedValue: AnyPublisher<Value, Never> {
        subject.eraseToAnyPublisher()
    }

    init(wrappedValue: Value) {
        self.value = wrappedValue
    }
}

final class AppListSearchModel: NSObject, ObservableObject {
    // Explicit publisher that is never fired so keystrokes do not trigger redundant
    // SwiftUI view re-renders before the list model debounces and filters.
    let objectWillChange = ObservableObjectPublisher()

    @SearchValueSubject var searchKeyword: String = ""
    @SearchValueSubject var searchScopeIndex: Int = 0

    weak var searchController: UISearchController?
    weak var forwardSearchBarDelegate: (any UISearchBarDelegate)?

    func clearSearch() {
        searchKeyword = ""
        if let searchController {
            if !(searchController.searchBar.text ?? "").isEmpty {
                searchController.searchBar.text = ""
            }
            if searchController.isActive {
                searchController.isActive = false
            }
        }
    }
}

extension AppListSearchModel: UISearchBarDelegate, UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        let newValue = searchController.searchBar.text ?? ""
        if newValue != searchKeyword {
            searchKeyword = newValue
        }
    }

    func searchBarShouldBeginEditing(_ searchBar: UISearchBar) -> Bool {
        forwardSearchBarDelegate?.searchBarShouldBeginEditing?(searchBar) ?? true
    }

    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarTextDidBeginEditing?(searchBar)
    }

    func searchBarShouldEndEditing(_ searchBar: UISearchBar) -> Bool {
        forwardSearchBarDelegate?.searchBarShouldEndEditing?(searchBar) ?? true
    }

    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarTextDidEndEditing?(searchBar)
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        forwardSearchBarDelegate?.searchBar?(searchBar, textDidChange: searchText)
    }

    func searchBar(_ searchBar: UISearchBar, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        forwardSearchBarDelegate?.searchBar?(searchBar, shouldChangeTextIn: range, replacementText: text) ?? true
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarSearchButtonClicked?(searchBar)
    }

    func searchBarBookmarkButtonClicked(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarBookmarkButtonClicked?(searchBar)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarCancelButtonClicked?(searchBar)
    }

    func searchBarResultsListButtonClicked(_ searchBar: UISearchBar) {
        forwardSearchBarDelegate?.searchBarResultsListButtonClicked?(searchBar)
    }

    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
        if selectedScope != searchScopeIndex {
            searchScopeIndex = selectedScope
        }
        forwardSearchBarDelegate?.searchBar?(searchBar, selectedScopeButtonIndexDidChange: selectedScope)
    }
}
