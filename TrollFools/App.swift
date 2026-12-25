//
//  App.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import Combine
import Foundation
import UIKit

final class App: ObservableObject {
    let bid: String
    let name: String
    let latinName: String
    let type: String
    let teamID: String
    let url: URL
    let version: String?
    let isAdvertisement: Bool

    @Published var isDetached: Bool
    @Published var isAllowedToAttachOrDetach: Bool
    @Published var isInjected: Bool
    @Published var hasPersistedAssets: Bool
    @Published var icon: UIImage?

    /// First-letter bucket used to group the app list. Computed once so a scope
    /// change does not transliterate every name again.
    let sectionKey: String
    var alternateIcon: UIImage?

    let isUser: Bool
    let isSystem: Bool
    let isFromApple: Bool
    let isFromTroll: Bool
    let isRemovable: Bool

    weak var appList: AppListModel?
    private var cancellables: Set<AnyCancellable> = []
    private var isLoadingIcon = false

    private static let reloadSubject = PassthroughSubject<String, Never>()
    private static let iconCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 512
        return cache
    }()
    private static let iconLoadQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.appIconLoader",
        qos: .userInitiated
    )
    private static let iconPrewarmQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.appIconPrewarm",
        qos: .utility
    )
    private static var displayScale: CGFloat = 3.0

    static func refreshDisplayScale() {
        if Thread.isMainThread {
            displayScale = UIScreen.main.scale
        } else {
            DispatchQueue.main.async {
                displayScale = UIScreen.main.scale
            }
        }
    }

    init(
        bid: String,
        name: String,
        type: String,
        teamID: String,
        url: URL,
        version: String? = nil,
        alternateIcon: UIImage? = nil,
        isAdvertisement: Bool = false
    ) {
        self.bid = bid
        self.name = name
        self.type = type
        self.teamID = teamID
        self.url = url
        self.version = version
        self.alternateIcon = alternateIcon
        self.isAdvertisement = isAdvertisement

        let isUser = type == "User"
        let isSystem = !isUser
        let isFromApple = bid.hasPrefix("com.apple.")
        self.isUser = isUser
        self.isSystem = isSystem
        self.isFromApple = isFromApple
        self.isFromTroll = isSystem && !isFromApple
        self.isRemovable = url.path.contains("/var/containers/Bundle/Application/")

        if isAdvertisement {
            self.isDetached = false
            self.isAllowedToAttachOrDetach = false
            self.isInjected = false
            self.hasPersistedAssets = false
            self.icon = nil
            self.sectionKey = "#"
            self.latinName = ""
            return
        }

        self.isDetached = InjectorV3.main.isMetadataDetachedInBundle(url)
        self.isAllowedToAttachOrDetach = isUser && InjectorV3.main.isAllowedToAttachOrDetachMetadataInBundle(url)
        self.isInjected = InjectorV3.main.checkIsInjectedAppBundle(url)
        self.hasPersistedAssets = InjectorV3.main.hasPersistedAssets(bid: bid)
        self.icon = Self.iconCache.object(forKey: bid as NSString)

        let transformed = Self.transliteratedLatin(for: name)
        self.sectionKey = Self.sectionKey(fromTransliterated: transformed)
        self.latinName = transformed?
            .components(separatedBy: .whitespaces)
            .joined() ?? ""

        Self.reloadSubject
            .filter { $0 == bid }
            .sink { [weak self] _ in
                self?._reload()
            }
            .store(in: &cancellables)
    }

    func loadIconIfNeeded() {
        guard !isAdvertisement, alternateIcon == nil, icon == nil else {
            return
        }
        let cacheKey = bid as NSString
        if let cached = Self.iconCache.object(forKey: cacheKey) {
            if Thread.isMainThread {
                icon = cached
            } else {
                DispatchQueue.main.async { [weak self] in
                    if self?.icon == nil {
                        self?.icon = cached
                    }
                }
            }
            return
        }
        let startLoad = { [weak self] in
            guard let self, self.icon == nil, !self.isLoadingIcon else { return }
            self.isLoadingIcon = true
            let bid = self.bid
            let scale = Self.displayScale
            Self.iconLoadQueue.async { [weak self] in
                let loaded = UIImage._applicationIconImage(forBundleIdentifier: bid, format: 0, scale: scale)
                if let loaded {
                    Self.iconCache.setObject(loaded, forKey: cacheKey)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.isLoadingIcon = false
                    if let loaded, self.icon == nil {
                        self.icon = loaded
                    }
                }
            }
        }
        if Thread.isMainThread {
            startLoad()
        } else {
            DispatchQueue.main.async(execute: startLoad)
        }
    }

    static func prewarmIcons(for apps: [App]) {
        let targets: [(App, String)] = apps.compactMap { app in
            guard !app.isAdvertisement, app.alternateIcon == nil, app.icon == nil else {
                return nil
            }
            return (app, app.bid)
        }
        guard !targets.isEmpty else { return }
        let scale = displayScale
        iconPrewarmQueue.async {
            for (app, bid) in targets {
                let cacheKey = bid as NSString
                if let cached = iconCache.object(forKey: cacheKey) {
                    DispatchQueue.main.async { [weak app] in
                        if let app, app.icon == nil {
                            app.icon = cached
                        }
                    }
                    continue
                }
                if let loaded = UIImage._applicationIconImage(forBundleIdentifier: bid, format: 0, scale: scale) {
                    iconCache.setObject(loaded, forKey: cacheKey)
                    DispatchQueue.main.async { [weak app] in
                        if let app, app.icon == nil {
                            app.icon = loaded
                        }
                    }
                }
            }
        }
    }

    static func sectionKey(for name: String) -> String {
        sectionKey(fromTransliterated: transliteratedLatin(for: name))
    }

    private static func transliteratedLatin(for name: String) -> String? {
        name
            .trimmingCharacters(in: .controlCharacters)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .applyingTransform(.stripCombiningMarks, reverse: false)?
            .applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)
    }

    private static func sectionKey(fromTransliterated latin: String?) -> String {
        var key = latin.map { String($0.prefix(1)).uppercased() } ?? "#"
        if key.isEmpty {
            key = "#"
        }
        if let scalar = UnicodeScalar(key), AppListModel.allowsSectionKey(scalar) {
            return key
        }
        return "#"
    }

    func reload() {
        Self.reloadSubject.send(bid)
    }

    static func notifyReload(bid: String) {
        reloadSubject.send(bid)
    }

    private func _reload() {
        guard !isAdvertisement else { return }

        let newDetached = InjectorV3.main.isMetadataDetachedInBundle(url)
        let newAllowed = isUser && InjectorV3.main.isAllowedToAttachOrDetachMetadataInBundle(url)
        let newInjected = InjectorV3.main.checkIsInjectedAppBundle(url)
        let newPersisted = InjectorV3.main.hasPersistedAssets(bid: bid)

        let apply = { [weak self] in
            guard let self else { return }
            let patchedStatusChanged = (self.isInjected != newInjected) || (self.hasPersistedAssets != newPersisted)

            if self.isDetached != newDetached {
                self.isDetached = newDetached
            }
            if self.isAllowedToAttachOrDetach != newAllowed {
                self.isAllowedToAttachOrDetach = newAllowed
            }
            if self.isInjected != newInjected {
                self.isInjected = newInjected
            }
            if self.hasPersistedAssets != newPersisted {
                self.hasPersistedAssets = newPersisted
            }

            if patchedStatusChanged, self.appList?.filter.showPatchedOnly == true {
                self.appList?.performFilter()
            }
        }

        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
}
