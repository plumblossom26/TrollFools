//
//  AppListCell.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import CocoaLumberjackSwift
import SwiftUI

struct AppListCell: View {
    @EnvironmentObject var appList: AppListModel

    @ObservedObject var app: App

    /// Presents the Quick Inject sheet focused on this app.
    /// The cell reads `AutoInjectManager.shared` lazily when building/invoking menu actions instead of observing it.
    var onQuickInject: ((App) -> Void)? = nil
    var onError: ((Error) -> Void)? = nil

    @available(iOS 15, *)
    private func highlighted(_ text: String, keyword: String) -> AttributedString {
        var attributedString = AttributedString(text)
        if let range = attributedString.range(of: keyword, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributedString[range].foregroundColor = .accentColor
        }
        return attributedString
    }

    @ViewBuilder
    private var appIconView: some View {
        if let image = app.alternateIcon ?? app.icon {
            if #available(iOS 15, *) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: 32, height: 32)
            } else {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(UIColor.secondarySystemFill))
                Image(systemName: "app.fill")
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
            }
            .frame(width: 32, height: 32)
        }
    }

    @ViewBuilder
    private var nameTextView: some View {
        let keyword = appList.filter.searchKeyword
        if #available(iOS 15, *), !keyword.isEmpty {
            Text(highlighted(app.name, keyword: keyword))
                .font(.headline)
                .lineLimit(1)
        } else {
            Text(app.name)
                .font(.headline)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var bidTextView: some View {
        let keyword = appList.filter.searchKeyword
        if #available(iOS 15, *), !keyword.isEmpty {
            Text(highlighted(app.bid, keyword: keyword))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(app.isAdvertisement ? 2 : 1)
        } else {
            Text(app.bid)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(app.isAdvertisement ? 2 : 1)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            appIconView

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    nameTextView

                    if appList.isFavorite(app.bid) {
                        Image(systemName: "star.fill")
                            .font(.subheadline)
                            .foregroundColor(.yellow)
                            .accessibilityLabel(NSLocalizedString("Favorites", comment: ""))
                            .transition(.opacity)
                    }

                    if app.isInjected || app.hasPersistedAssets {
                        Image(systemName: app.isInjected ? "bandage" : "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundColor(.orange)
                            .accessibilityLabel(app.isInjected ? NSLocalizedString("Patched", comment: "") : NSLocalizedString("Includes Disabled PlugIns", comment: ""))
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut, value: combines(
                    app.isInjected,
                    app.hasPersistedAssets,
                    appList.isFavorite(app.bid)
                ))

                bidTextView
            }

            Spacer(minLength: 8)

            if let version = app.version {
                if app.isUser && app.isDetached {
                    HStack(spacing: 4) {
                        Image(systemName: "lock")
                            .font(.subheadline)
                            .foregroundColor(.red)
                            .accessibilityLabel(NSLocalizedString("Pinned Version", comment: ""))

                        Text(version)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .layoutPriority(1)
                } else {
                    Text(version)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                }
            } else if app.isAdvertisement {
                Image("badge-ad")
                    .foregroundColor(.secondary)
                    .scaleEffect(1.2)
                    .accessibilityLabel(NSLocalizedString("This is an advertisement.", comment: ""))
            }
        }
        .onAppear {
            app.loadIconIfNeeded()
        }
        .contextMenu {
            if !app.isAdvertisement {
                cellContextMenuWrapper
            }
        }
        .background(cellBackground)
    }

    @ViewBuilder
    var favoriteMenuButton: some View {
        Button {
            appList.toggleFavorite(app.bid)
        } label: {
            if appList.isFavorite(app.bid) {
                Label(NSLocalizedString("Remove from Favorites", comment: ""), systemImage: "star.slash")
            } else {
                Label(NSLocalizedString("Add to Favorites", comment: ""), systemImage: "star")
            }
        }
    }

    @ViewBuilder
    var cellContextMenu: some View {
        if !appList.isSelectorMode {
            Button {
                launch()
            } label: {
                Label(NSLocalizedString("Launch", comment: ""), systemImage: "arrow.up.forward.app")
            }
        }

        favoriteMenuButton

        if !appList.isSelectorMode {
            let runnableRuleIDs = runnableQuickInjectRuleIDs
            if runnableRuleIDs.isEmpty {
                Button {
                    onQuickInject?(app)
                } label: {
                    Label(NSLocalizedString("Set Up Quick Inject…", comment: ""), systemImage: "bolt.circle")
                }
            } else {
                Button {
                    quickInject(ruleIDs: runnableRuleIDs)
                } label: {
                    Label(NSLocalizedString("Quick Inject Now", comment: ""), systemImage: "bolt.fill")
                }

                Button {
                    onQuickInject?(app)
                } label: {
                    Label(NSLocalizedString("Manage Quick Inject…", comment: ""), systemImage: "bolt.circle")
                }
            }

            normalContextMenuItems
        }
    }

    @ViewBuilder
    var normalContextMenuItems: some View {
        if AppListModel.hasTrollStore && app.isAllowedToAttachOrDetach {
            if app.isDetached {
                Button {
                    setMetadataDetached(false)
                } label: {
                    Label(NSLocalizedString("Unlock Version", comment: ""), systemImage: "lock.open")
                }
            } else {
                Button {
                    setMetadataDetached(true)
                } label: {
                    Label(NSLocalizedString("Lock Version", comment: ""), systemImage: "lock")
                }
            }
        }

        if isFilzaInstalled {
            Button {
                openInFilza()
            } label: {
                Label(NSLocalizedString("Show in Filza", comment: ""), systemImage: "folder")
            }
        }
    }

    @ViewBuilder
    var cellContextMenuWrapper: some View {
        if #available(iOS 16, *) {
            // iOS 16+
            cellContextMenu
        } else {
            if #available(iOS 15, *) { }
            else {
                // iOS 14
                cellContextMenu
            }
        }
    }

    @ViewBuilder
    var cellBackground: some View {
        if #available(iOS 15, *) {
            if #available(iOS 16, *) { }
            else {
                // iOS 15
                Color.clear
                    .contextMenu {
                        if !app.isAdvertisement {
                            cellContextMenu
                        }
                    }
                    .id(combines(app.isDetached, appList.isFavorite(app.bid), isFilzaInstalled))
            }
        }
    }

    private var runnableQuickInjectRuleIDs: [UUID] {
        AutoInjectManager.shared
            .rules(targeting: app.bid)
            .filter { $0.isEnabled && !$0.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.id)
    }

    private func launch() {
        LSApplicationWorkspace.default().openApplication(withBundleID: app.bid)
    }

    private func setMetadataDetached(_ detached: Bool) {
        let app = self.app
        let appList = self.appList
        let onError = self.onError
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try InjectorV3(app.url).setMetadataDetached(detached)
                DispatchQueue.main.async {
                    app.reload()
                    appList.isRebuildNeeded = true
                }
            } catch {
                DDLogError("\(error)", ddlog: InjectorV3.main.logger)
                DispatchQueue.main.async {
                    onError?(error)
                }
            }
        }
    }

    private func quickInject(ruleIDs: [UUID]) {
        guard !ruleIDs.isEmpty else {
            onQuickInject?(app)
            return
        }

        AutoInjectManager.shared.manualCheckAndInjectAll(
            ruleIDs: ruleIDs,
            preferredLaunchBundleID: app.bid,
            restrictToBundleID: app.bid
        )
    }

    var isFilzaInstalled: Bool { appList.isFilzaInstalled }

    private func openInFilza() {
        appList.openInFilza(app.url)
    }
}
