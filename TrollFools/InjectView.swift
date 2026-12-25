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
    let hostPreferences: [String: InjectorV3.HostPreference]
    let replacing: InjectedPlugIn?

    @State var injectResult: Result<SuccessPayload, Error>?
    @State private var didStart = false
    @State private var stageText = NSLocalizedString("Preparing plug-ins…", comment: "")
    @StateObject fileprivate var viewControllerHost = ViewControllerHost()

    @AppStorage var useWeakReference: Bool
    @AppStorage var preferMainExecutable: Bool
    @AppStorage var useFrameworkEnumerationFallback: Bool
    @AppStorage var injectStrategy: InjectorV3.Strategy

    init(
        _ app: App,
        urlList: [URL],
        hostPreferences: [String: InjectorV3.HostPreference] = [:],
        replacing: InjectedPlugIn? = nil
    ) {
        self.app = app
        self.urlList = urlList
        self.hostPreferences = hostPreferences
        self.replacing = replacing
        _useWeakReference = AppStorage(wrappedValue: true, "UseWeakReference-\(app.bid)")
        _preferMainExecutable = AppStorage(wrappedValue: false, "PreferMainExecutable-\(app.bid)")
        _useFrameworkEnumerationFallback = AppStorage(wrappedValue: true, "UseFrameworkEnumerationFallback-\(app.bid)")
        _injectStrategy = AppStorage(wrappedValue: .lexicographic, "InjectStrategy-\(app.bid)")
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 15, *) {
            selectorAwareBody
                .interactiveDismissDisabled(injectResult == nil)
        } else {
            selectorAwareBody
        }
    }

    @ViewBuilder
    private var selectorAwareBody: some View {
        if appList.isSelectorMode {
            bodyContent
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(NSLocalizedString("Done", comment: "")) {
                            viewControllerHost.viewController?.navigationController?
                                .dismiss(animated: true)
                        }
                        .disabled(injectResult == nil)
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
                case let .failure(error):
                    FailureView(
                        title: NSLocalizedString("Failed", comment: ""),
                        error: error,
                        onRetry: canRetry ? retryInjection : nil
                    )
                }
            } else {
                VStack(spacing: 12) {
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

                    if !stageText.isEmpty {
                        Text(stageText)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding()
            }
        }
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
            guard !didStart else {
                return
            }
            didStart = true
            runInjection()
        }
        .onDisappear {
            viewControllerHost.viewController?.navigationController?
                .view.isUserInteractionEnabled = true
        }
    }

    private var canRetry: Bool {
        !urlList.isEmpty && urlList.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func retryInjection() {
        injectResult = nil
        stageText = NSLocalizedString("Preparing plug-ins…", comment: "")
        viewControllerHost.viewController?.navigationController?
            .view.isUserInteractionEnabled = false
        runInjection()
    }

    private func runInjection() {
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

    private func updateStage(_ text: String) {
        DispatchQueue.main.async {
            stageText = text
        }
    }

    private func inject() -> Result<SuccessPayload, Error> {
        var activeInjector: InjectorV3?
        var logFileURL: URL?

        do {
            guard !urlList.isEmpty else {
                throw InjectorV3.Error.generic(NSLocalizedString("No valid plug-ins found.", comment: ""))
            }

            updateStage(NSLocalizedString("Preparing plug-ins…", comment: ""))

            let injector = try InjectorV3(app.url)
            activeInjector = injector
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

            // Validate and expand assets before mutating any existing plug-in.
            let expandedURLs = try injector.expandPlugInPackages(urlList)
            let newAssetNames = Set(expandedURLs.map(\.lastPathComponent))

            var preferences = hostPreferences
            if let inheritedPreference = hostPreferences.values.first {
                for url in expandedURLs where preferences[url.lastPathComponent] == nil {
                    preferences[url.lastPathComponent] = inheritedPreference
                }
            }

            if let replacing, replacing.isEnabled,
               let plan = InjectorV3.replacementInjectionPlan(bundleURL: app.url, plugInURL: replacing.url)
            {
                if plan.forcesMainExecutable {
                    injector.preferMainExecutable = true
                }
                for url in expandedURLs {
                    preferences[url.lastPathComponent] = plan.preference
                }
            }

            let oldPersistedURL = replacing.map {
                injector.persistentPlugInsDirectoryURL.appendingPathComponent($0.url.lastPathComponent)
            }
            var didEjectOldPlugIn = false

            if let replacing {
                updateStage(NSLocalizedString("Replacing plug-in…", comment: ""))
                if replacing.isEnabled {
                    // Preserve persisted copy while replacing so failure can roll back cleanly.
                    try injector.eject([replacing.url], shouldDesist: false)
                    didEjectOldPlugIn = true
                }
            }

            updateStage(NSLocalizedString("Injecting & signing…", comment: ""))

            do {
                try injector.inject(expandedURLs, shouldPersist: true, hostPreferences: preferences)
            } catch {
                if didEjectOldPlugIn,
                   let oldPersistedURL,
                   FileManager.default.fileExists(atPath: oldPersistedURL.path)
                {
                    DDLogWarn(
                        "Replacement failed; attempting to restore previous plug-in \(oldPersistedURL.lastPathComponent)",
                        ddlog: injector.logger
                    )
                    try? injector.injectUsingStoredHosts([oldPersistedURL], shouldPersist: false)
                }
                throw error
            }

            if let replacing, !newAssetNames.contains(replacing.url.lastPathComponent) {
                injector.desist([replacing.url])
            }

            AppUpdateRestoreEngine.recordActiveSnapshot(
                bid: app.bid,
                bundleURL: app.url,
                appName: app.name
            )
            AutoInjectManager.shared.refreshRestoreStateAsync()

            injector.logger.flushLog()

            return .success(SuccessPayload(
                logFileURL: injector.latestLogFileURL,
                didUseFallback: injector.didUseMachOEnumerationFallback,
                rememberedRuleIDs: []
            ))
        } catch {
            let activeLogger = activeInjector?.logger ?? InjectorV3.main.logger
            DDLogError("\(error)", ddlog: activeLogger)
            activeInjector?.logger.flushLog()

            var userInfo: [String: Any] = [
                NSLocalizedDescriptionKey: error.localizedDescription,
            ]

            if let resolvedLogURL = activeInjector?.latestLogFileURL ?? logFileURL {
                userInfo[NSURLErrorKey] = resolvedLogURL
            }

            let nsErr = NSError(domain: Constants.gErrorDomain, code: 0, userInfo: userInfo)

            return .failure(nsErr)
        }
    }
}
