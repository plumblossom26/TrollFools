//
//  TrollFoolsApp.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import SwiftUI
import UIKit

enum AppIconMode: String, CaseIterable, Identifiable {
    case auto
    case light
    case dark

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .auto:
            return NSLocalizedString("Follow System", comment: "")
        case .light:
            return NSLocalizedString("Light Icon", comment: "")
        case .dark:
            return NSLocalizedString("Dark Icon", comment: "")
        }
    }

    var systemImage: String {
        switch self {
        case .auto:
            return "circle.lefthalf.fill"
        case .light:
            return "sun.max"
        case .dark:
            return "moon.stars"
        }
    }
}

enum AppIconManager {
    static let storageKey = "AppIconMode"
    static let lightIconName = "AppIconLight"
    static let darkIconName = "AppIconDark"

    static func sync(modeRawValue: String, colorScheme: ColorScheme) {
        let mode = AppIconMode(rawValue: modeRawValue) ?? .auto
        sync(mode: mode, colorScheme: colorScheme)
    }

    static func sync(mode: AppIconMode, colorScheme: ColorScheme) {
        let targetIconName: String?
        switch mode {
        case .auto:
            if #available(iOS 18, *) {
                // Primary AppIcon includes native iOS 18 Light / Dark / Tinted appearances.
                targetIconName = nil
            } else {
                targetIconName = (colorScheme == .dark) ? darkIconName : nil
            }
        case .light:
            if #available(iOS 18, *) {
                // Override iOS 18 automatic dark icon when user explicitly prefers Light.
                targetIconName = lightIconName
            } else {
                targetIconName = nil
            }
        case .dark:
            targetIconName = darkIconName
        }

        applyAlternateIcon(targetIconName)
    }

    private static func applyAlternateIcon(_ iconName: String?) {
        let perform: () -> Void = {
            let application = UIApplication.shared
            guard application.supportsAlternateIcons else { return }
            guard application.alternateIconName != iconName else { return }

            let selector = NSSelectorFromString("_setAlternateIconName:completionHandler:")
            if application.responds(to: selector) {
                typealias SilentSetIconIMP = @convention(c) (
                    AnyObject,
                    Selector,
                    NSString?,
                    (@convention(block) (NSError?) -> Void)?
                ) -> Void
                let imp = application.method(for: selector)
                let fn = unsafeBitCast(imp, to: SilentSetIconIMP.self)
                fn(application, selector, iconName as NSString?, nil)
            } else {
                application.setAlternateIconName(iconName, completionHandler: nil)
            }
        }

        if Thread.isMainThread {
            perform()
        } else {
            DispatchQueue.main.async(execute: perform)
        }
    }
}

private struct AppIconSyncHost: View {
    @AppStorage(AppIconManager.storageKey) private var iconModeRaw: String = AppIconMode.auto.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                AppIconManager.sync(modeRawValue: iconModeRaw, colorScheme: colorScheme)
            }
            .onChange(of: iconModeRaw) { newValue in
                AppIconManager.sync(modeRawValue: newValue, colorScheme: colorScheme)
            }
            .onChange(of: colorScheme) { newScheme in
                AppIconManager.sync(modeRawValue: iconModeRaw, colorScheme: newScheme)
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    AppIconManager.sync(modeRawValue: iconModeRaw, colorScheme: colorScheme)
                }
            }
    }
}

@main
enum TrollFoolsEntry {
    static func main() {
        if CommandLine.arguments.contains(AppUpdateRestoreEngine.daemonArgument) {
            AppUpdateDaemon.runMainLoop()
        }
        TrollFoolsApp.main()
    }
}

struct TrollFoolsApp: SwiftUI.App {

    @AppStorage("isDisclaimerHiddenV2")
    var isDisclaimerHidden: Bool = false

    @StateObject private var appList = AppListModel()
    @State private var deferredOpenURL: URL?

    init() {
        App.refreshDisplayScale()
        let launchDate = Date()
        DispatchQueue.global(qos: .utility).async {
            InjectorV3.migrateLegacyPersistentMetadataIfNeeded()
            // Avoid wiping temporaryRoot if the background restore daemon is actively mid-injection,
            // and preserve any temporary files created after this launch (e.g. cold-launch open-with).
            _ = AppUpdateRestoreEngine.withFileLock(
                at: AppUpdateRestoreEngine.restoreLockFileURL,
                nonBlocking: true
            ) {
                let fm = FileManager.default
                let root = InjectorV3.temporaryRoot
                guard let items = try? fm.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
                    options: []
                ) else {
                    return
                }
                for item in items {
                    let values = try? item.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
                    let itemDate = values?.contentModificationDate ?? values?.creationDate
                    if let itemDate, itemDate >= launchDate {
                        continue
                    }
                    try? fm.removeItem(at: item)
                }
            }
        }
        _ = AutoInjectManager.shared
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if isDisclaimerHidden {
                    AppListView(deferredOpenURL: $deferredOpenURL)
                        .environmentObject(appList)
                        .transition(.opacity)
                } else {
                    DisclaimerView(isDisclaimerHidden: $isDisclaimerHidden)
                        .onOpenURL { url in
                            deferredOpenURL = url
                        }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut, value: isDisclaimerHidden)
            .background(AppIconSyncHost())
        }
    }
}
