//
//  TrollFoolsApp.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import SwiftUI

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

    init() {
        // Avoid wiping temporaryRoot if the background restore daemon is actively mid-injection.
        _ = AppUpdateRestoreEngine.withFileLock(
            at: AppUpdateRestoreEngine.restoreLockFileURL,
            nonBlocking: true
        ) {
            try? FileManager.default.removeItem(at: InjectorV3.temporaryRoot)
        }
        _ = AutoInjectManager.shared
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if isDisclaimerHidden {
                    AppListView()
                        .environmentObject(AppListModel())
                        .transition(.opacity)
                } else {
                    DisclaimerView(isDisclaimerHidden: $isDisclaimerHidden)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut, value: isDisclaimerHidden)
        }
    }
}
