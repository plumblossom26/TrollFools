//
//  InjectView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import CocoaLumberjackSwift
import SwiftUI

struct InjectView: View {
    struct SuccessPayload {
        let logFileURL: URL?
        let didUseFallback: Bool
        let rememberedRuleIDs: [UUID]
    }

    @EnvironmentObject var appList: AppListModel

    let app: App
    let urlList: [URL]
    let sourceURLs: [URL]
    let hostPreferences: [String: InjectorV3.HostPreference]
    let replacing: InjectedPlugIn?

    @State var injectResult: Result<SuccessPayload, Error>?
    @StateObject fileprivate var viewControllerHost = ViewControllerHost()

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy

    init(
        _ app: App,
        urlList: [URL],
        sourceURLs: [URL]? = nil,
        hostPreferences: [String: InjectorV3.HostPreference] = [:],
        replacing: InjectedPlugIn? = nil
    ) {
        self.app = app
        self.urlList = urlList
        self.sourceURLs = sourceURLs ?? urlList
        self.hostPreferences = hostPreferences
        self.replacing = replacing
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
    }

    var body: some View {
        if appList.isSelectorMode {
            bodyContent
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(NSLocalizedString("Done", comment: "")) {
                            viewControllerHost.viewController?.navigationController?
                                .dismiss(animated: true)
                        }
                    }
                }
        } else {
            bodyContent
        }
    }

    var bodyContent: some View {
        VStack {
            if let injectResult {
                switch injectResult {
                case let .success(payload):
                    SuccessView(
                        title: NSLocalizedString("Completed", comment: ""),
                        subtitle: payload.didUseFallback
                            ? NSLocalizedString("Completed with compatibility mode. The plug-in may start working after opening some app features.", comment: "")
                            : nil,
                        logFileURL: payload.logFileURL,
                        rememberedRuleIDs: payload.rememberedRuleIDs,
                        targetBid: app.bid,
                        targetAppName: app.name
                    )
                    .onAppear {
                        app.reload()
                    }
                case let .failure(error):
                    FailureView(
                        title: NSLocalizedString("Failed", comment: ""),
                        error: error
                    )
                    .onAppear {
                        app.reload()
                    }
                }
            } else {
                if #available(iOS 16, *) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .padding(.all, 20)
                        .controlSize(.large)
                } else {
                    // Fallback on earlier versions
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .padding(.all, 20)
                        .scaleEffect(2.0)
                }

                Text(replacing == nil
                    ? NSLocalizedString("Injecting", comment: "")
                    : NSLocalizedString("Replacing", comment: ""))
                    .font(.headline)
            }
        }
        .padding()
        .animation(.easeOut, value: injectResult == nil)
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .onViewWillAppear { viewController in
            viewControllerHost.viewController = viewController
            if injectResult == nil {
                viewController.navigationController?
                    .view.isUserInteractionEnabled = false
            }
        }
        .onAppear {
            DispatchQueue.global(qos: .userInitiated).async {
                let result = inject()

                DispatchQueue.main.async {
                    injectResult = result
                    app.reload()
                    viewControllerHost.viewController?.navigationController?
                        .view.isUserInteractionEnabled = true
                }
            }
        }
        .onDisappear {
            viewControllerHost.viewController?.navigationController?
                .view.isUserInteractionEnabled = true
        }
    }

    private func inject() -> Result<SuccessPayload, Error> {
        var logFileURL: URL?

        do {
            let injector = try InjectorV3(app.url)
            logFileURL = injector.latestLogFileURL

            if injector.appID.isEmpty {
                injector.appID = app.bid
            }

            if injector.teamID.isEmpty {
                injector.teamID = app.teamID
            }

            injector.useWeakReference = useWeakReference
            injector.preferMainExecutable = preferMainExecutable
            injector.useFrameworkEnumerationFallback = useFrameworkEnumerationFallback
            injector.injectStrategy = injectStrategy

            var preferences = hostPreferences
            if let replacing, replacing.isEnabled,
               let plan = InjectorV3.replacementInjectionPlan(bundleURL: app.url, plugInURL: replacing.url)
            {
                if plan.forcesMainExecutable {
                    injector.preferMainExecutable = true
                }
                if preferences.isEmpty {
                    for url in urlList {
                        preferences[url.lastPathComponent] = plan.preference
                    }
                } else {
                    for key in Array(preferences.keys) {
                        preferences[key] = plan.preference
                    }
                }
            }

            if let replacing {
                if replacing.isEnabled {
                    try injector.eject([replacing.url], shouldDesist: true)
                } else {
                    injector.desist([replacing.url])
                }
            }

            try injector.inject(urlList, shouldPersist: true, hostPreferences: preferences)

            AppUpdateRestoreEngine.recordActiveSnapshot(
                bid: app.bid,
                bundleURL: app.url,
                appName: app.name
            )
            AutoInjectManager.shared.refreshRestoreStateAsync()

            return .success(SuccessPayload(
                logFileURL: injector.latestLogFileURL,
                didUseFallback: injector.didUseMachOEnumerationFallback,
                rememberedRuleIDs: []
            ))

        } catch {
            DDLogError("\(error)", ddlog: InjectorV3.main.logger)

            var userInfo: [String: Any] = [
                NSLocalizedDescriptionKey: error.localizedDescription,
            ]

            if let logFileURL {
                userInfo[NSURLErrorKey] = logFileURL
            }

            let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

            return .failure(nsErr)
        }
    }
}
