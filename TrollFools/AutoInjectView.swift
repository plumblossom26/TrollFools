//
//  AutoInjectView.swift
//  TrollFools
//
//  Quick Inject (便捷注入) — Streamlined, strictly manual check & batch injection UI.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - iOS 14-Safe SF Symbol Helpers

private enum QuickInjectSymbols {
    static var filter: String {
        if #available(iOS 15, *) {
            return "line.3.horizontal.decrease"
        }
        return "line.horizontal.3.decrease"
    }

    static var missingApp: String {
        if #available(iOS 15, *) {
            return "app.dashed"
        }
        return "questionmark.square.dashed"
    }

    static var selectApps: String {
        if #available(iOS 15, *) {
            return "app.badge.checkmark"
        }
        return "checkmark.circle"
    }
}

// MARK: - Status Banner

struct AutoInjectStatusBannerView: View {
    let banner: AutoInjectManager.StatusBanner
    let onOpenTarget: (() -> Void)?
    let onCancelLaunch: (() -> Void)?
    let onCancelRun: (() -> Void)?
    let onDismiss: () -> Void

    init(
        banner: AutoInjectManager.StatusBanner,
        onOpenTarget: (() -> Void)? = nil,
        onCancelLaunch: (() -> Void)? = nil,
        onCancelRun: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.banner = banner
        self.onOpenTarget = onOpenTarget
        self.onCancelLaunch = onCancelLaunch
        self.onCancelRun = onCancelRun
        self.onDismiss = onDismiss
    }

    private var showsBottomActionRow: Bool {
        if banner.isRunning {
            return true
        }
        return banner.launchTarget != nil && (onOpenTarget != nil || (banner.countdownSeconds != nil && onCancelLaunch != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(banner.isRunning
                            ? Color.accentColor.opacity(0.14)
                            : (banner.isError ? Color.red.opacity(0.14) : Color.green.opacity(0.14)))
                        .frame(width: 32, height: 32)

                    if banner.isRunning {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle())
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: banner.isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(banner.isError ? .red : .green)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle = banner.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(banner.countdownSeconds != nil ? .accentColor : .secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 4)

                if !banner.isRunning {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color(UIColor.tertiarySystemFill)))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel(NSLocalizedString("Dismiss", comment: ""))
                }
            }

            if showsBottomActionRow {
                HStack(spacing: 8) {
                    Spacer()

                    if banner.isRunning {
                        Button {
                            if let onCancelRun {
                                onCancelRun()
                            } else {
                                AutoInjectManager.shared.cancelCurrentRun()
                            }
                        } label: {
                            Text(NSLocalizedString("Cancel", comment: ""))
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundColor(.primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                        }
                        .buttonStyle(PlainButtonStyle())
                    } else if banner.launchTarget != nil, banner.countdownSeconds != nil {
                        if let onCancelLaunch {
                            Button(action: onCancelLaunch) {
                                Text(NSLocalizedString("Cancel", comment: ""))
                                    .font(.caption)
                                    .fontWeight(.medium)
                                    .foregroundColor(.primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                            }
                            .buttonStyle(PlainButtonStyle())
                        }

                        if let onOpenTarget {
                            Button(action: onOpenTarget) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.up.forward.app.fill")
                                        .font(.caption2)
                                    Text(NSLocalizedString("Open Now", comment: ""))
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.accentColor))
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    } else if banner.launchTarget != nil, let onOpenTarget {
                        Button(action: onOpenTarget) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.up.forward.app.fill")
                                    .font(.caption2)
                                Text(NSLocalizedString("Open App", comment: ""))
                                    .font(.caption)
                                    .fontWeight(.semibold)
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.accentColor))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(bannerBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    banner.isError ? Color.red.opacity(0.32) : Color.primary.opacity(0.08),
                    lineWidth: 0.8
                )
        )
        .shadow(color: Color.black.opacity(0.14), radius: 12, x: 0, y: 5)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var bannerBackground: some View {
        if #available(iOS 15, *) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.regularMaterial)
        } else {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
        }
    }
}

// MARK: - Main Quick Inject View (便捷注入)

struct AutoInjectView: View {
    enum ActiveSheet: Identifiable {
        case newRule(prefillBid: String?)
        case editRule(AutoInjectRule)
        case quickPickFolder(app: App)

        var id: String {
            switch self {
            case let .newRule(bid): return "new-\(bid ?? "any")"
            case let .editRule(rule): return "edit-\(rule.id.uuidString)"
            case let .quickPickFolder(app): return "pick-folder-\(app.bid)"
            }
        }
    }

    enum PendingAlert: Identifiable {
        case forceReinject(AutoInjectRule)
        case resetHistory(AutoInjectRule)
        case bookmarkWarning(String)

        var id: String {
            switch self {
            case let .forceReinject(rule): return "force-\(rule.id.uuidString)"
            case let .resetHistory(rule): return "reset-\(rule.id.uuidString)"
            case let .bookmarkWarning(msg): return "bookmark-\(msg)"
            }
        }
    }

    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject var appList: AppListModel
    @ObservedObject private var manager = AutoInjectManager.shared

    let focusApp: App?

    @State private var activeSheet: ActiveSheet?
    @State private var pendingAlert: PendingAlert?
    @State private var showAllRulesWhenFocused = false

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    init(focusApp: App? = nil) {
        self.focusApp = focusApp
    }

    private var focusedRuleCount: Int {
        guard let focusApp else { return manager.rules.count }
        return manager.rules.filter { $0.targetBundleIDs.contains(focusApp.bid) }.count
    }

    private var displayedRules: [AutoInjectRule] {
        guard let focusApp, !showAllRulesWhenFocused else {
            return manager.rules
        }
        return manager.rules.filter { $0.targetBundleIDs.contains(focusApp.bid) }
    }

    private var runnableDisplayedRuleIDs: [UUID] {
        displayedRules
            .filter { $0.isEnabled && !$0.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.id)
    }

    private var primaryButtonInsets: EdgeInsets {
        if #available(iOS 15, *) {
            return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        }
        return EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16)
    }

    var body: some View {
        NavigationView {
            ZStack(alignment: .top) {
                List {
                    if let focusApp {
                        focusAppHeaderSection(focusApp)
                    }

                    if !runnableDisplayedRuleIDs.isEmpty {
                        Section {
                            Button {
                                manager.manualCheckAndInjectAll(
                                    ruleIDs: runnableDisplayedRuleIDs,
                                    force: false,
                                    preferredLaunchBundleID: focusApp?.bid
                                )
                            } label: {
                                HStack(spacing: 10) {
                                    if manager.isScanning || manager.isInjecting {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                    } else {
                                        Image(systemName: "bolt.fill")
                                            .font(.system(size: 16, weight: .bold))
                                    }

                                    Text(NSLocalizedString("Check & Inject New Plug-Ins", comment: ""))
                                        .font(.headline)

                                    Spacer()

                                    if runnableDisplayedRuleIDs.count > 1 {
                                        Text("\(runnableDisplayedRuleIDs.count)")
                                            .font(.caption)
                                            .fontWeight(.bold)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Capsule().fill(Color.white.opacity(0.22)))
                                    } else {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .bold))
                                            .opacity(0.8)
                                    }
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(
                                            (manager.isScanning || manager.isInjecting)
                                                ? Color.accentColor.opacity(0.65)
                                                : Color.accentColor
                                        )
                                )
                            }
                            .buttonStyle(PlainButtonStyle())
                            .listRowInsets(primaryButtonInsets)
                            .listRowBackground(Color.clear)
                            .disabled(manager.isScanning || manager.isInjecting)
                        } footer: {
                            Text(NSLocalizedString("Manual only: scans the specified folder(s) and injects any new matching deb / dylib / zip / framework / bundle plug-ins (1 or multiple at once). Nothing runs automatically.", comment: ""))
                                .font(.caption)
                        }
                    }

                    rulesSection
                    historyLinkSection
                }
                .listStyle(InsetGroupedListStyle())

                if let banner = manager.activeBanner {
                    AutoInjectStatusBannerView(
                        banner: banner,
                        onOpenTarget: {
                            manager.openBannerTargetNow()
                        },
                        onCancelLaunch: {
                            manager.cancelPendingLaunch()
                        },
                        onCancelRun: {
                            manager.cancelCurrentRun()
                        },
                        onDismiss: {
                            manager.dismissBanner()
                        }
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: manager.activeBanner)
            .navigationTitle(NSLocalizedString("Quick Inject", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(NSLocalizedString("Done", comment: "")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        activeSheet = .newRule(prefillBid: focusApp?.bid)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel(NSLocalizedString("Add Rule", comment: ""))
                }
            }
            .sheet(item: $activeSheet) { sheet in
                switch sheet {
                case let .quickPickFolder(app):
                    AutoInjectDocumentPicker(mode: .folder) { url, bookmark, bookmarkError in
                        _ = manager.quickAddFolderRule(
                            for: app.bid,
                            appName: app.name,
                            folderURL: url,
                            bookmarkData: bookmark
                        )
                        if let bookmarkError, !bookmarkError.isEmpty {
                            pendingAlert = .bookmarkWarning(bookmarkError)
                        }
                    }

                case let .newRule(prefillBid):
                    AutoInjectRuleEditorView(
                        initialRule: AutoInjectRule(
                            name: "",
                            isEnabled: true,
                            sourceKind: .folder,
                            sourcePath: "",
                            filenamePattern: "",
                            targetBundleIDs: prefillBid.map { [$0] } ?? [],
                            replaceExisting: true,
                            relaunchAfterInject: false
                        ),
                        isNew: true
                    )
                    .environmentObject(appList)

                case let .editRule(rule):
                    AutoInjectRuleEditorView(initialRule: rule, isNew: false)
                        .environmentObject(appList)
                }
            }
            .alert(item: $pendingAlert) { item in
                switch item {
                case let .forceReinject(rule):
                    return Alert(
                        title: Text(NSLocalizedString("Force Re-inject?", comment: "")),
                        message: Text(String(
                            format: NSLocalizedString("This will re-inject all matching plug-ins for \"%@\" even if they were already injected.", comment: ""),
                            rule.displayName
                        )),
                        primaryButton: .destructive(Text(NSLocalizedString("Force Re-inject", comment: ""))) {
                            manager.scanRule(
                                id: rule.id,
                                force: true,
                                preferredLaunchBundleID: focusApp?.bid
                            )
                        },
                        secondaryButton: .cancel()
                    )

                case let .resetHistory(rule):
                    return Alert(
                        title: Text(NSLocalizedString("Reset Injected Record?", comment: "")),
                        message: Text(String(
                            format: NSLocalizedString("Clears remembered file hashes for \"%@\" so existing matching plug-ins will be treated as new on the next check.", comment: ""),
                            rule.displayName
                        )),
                        primaryButton: .destructive(Text(NSLocalizedString("Reset Injected Record", comment: ""))) {
                            manager.clearRuleInjectedHistory(id: rule.id)
                        },
                        secondaryButton: .cancel()
                    )

                case let .bookmarkWarning(detail):
                    return Alert(
                        title: Text(NSLocalizedString("Folder Bookmark Warning", comment: "")),
                        message: Text(String(
                            format: NSLocalizedString("Saved the folder path, but creating a persistent Files/SMB bookmark failed: %@", comment: ""),
                            detail
                        )),
                        dismissButton: .default(Text(NSLocalizedString("OK", comment: "")))
                    )
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear {
            manager.beginQuickInjectSheetPresentation()
        }
        .onDisappear {
            manager.endQuickInjectSheetPresentation()
        }
    }

    // MARK: - Focus App Header Section

    private func focusAppHeaderSection(_ app: App) -> some View {
        Section {
            HStack(spacing: 12) {
                Image(uiImage: app.alternateIcon ?? app.icon ?? UIImage())
                    .resizable()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.headline)
                            .lineLimit(1)

                        if let version = app.version {
                            Text(version)
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                        }
                    }

                    Text(app.bid)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Button {
                    manager.openApplication(bundleID: app.bid)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.forward.app.fill")
                            .font(.caption2)
                        Text(NSLocalizedString("Open App", comment: ""))
                            .font(.caption)
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: - Rules List Section

    private var rulesSection: some View {
        Section {
            if focusApp != nil && (showAllRulesWhenFocused || manager.rules.count > focusedRuleCount) {
                Toggle(NSLocalizedString("Show All Apps", comment: ""), isOn: $showAllRulesWhenFocused)
                    .font(.subheadline)
            }

            if displayedRules.isEmpty {
                VStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.12))
                            .frame(width: 52, height: 52)
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 24))
                            .foregroundColor(.accentColor)
                    }

                    VStack(spacing: 4) {
                        Text(NSLocalizedString("No Quick Inject Rules Yet", comment: ""))
                            .font(.headline)
                        Text(NSLocalizedString("Add a folder path and optional name keyword (e.g. WCRefine). Tap Check & Inject whenever you want to inject new matching deb / dylib / zip / framework / bundle files.", comment: ""))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if let focusApp, !showAllRulesWhenFocused {
                        VStack(spacing: 8) {
                            Button {
                                activeSheet = .quickPickFolder(app: focusApp)
                            } label: {
                                Label(
                                    String(format: NSLocalizedString("Pick Folder for %@…", comment: ""), focusApp.name),
                                    systemImage: "folder.badge.plus"
                                )
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.accentColor))
                            }
                            .buttonStyle(PlainButtonStyle())

                            Button {
                                activeSheet = .newRule(prefillBid: focusApp.bid)
                            } label: {
                                Text(NSLocalizedString("Custom Rule…", comment: ""))
                                    .font(.footnote)
                                    .fontWeight(.medium)
                                    .foregroundColor(.accentColor)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        .padding(.top, 2)
                    } else {
                        Button {
                            activeSheet = .newRule(prefillBid: focusApp?.bid)
                        } label: {
                            Label(NSLocalizedString("Add Quick Inject Rule…", comment: ""), systemImage: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.accentColor))
                        }
                        .buttonStyle(PlainButtonStyle())
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                ForEach(displayedRules) { rule in
                    ruleRow(rule)
                }
                .onDelete { offsets in
                    let ids = offsets.map { displayedRules[$0].id }
                    ids.forEach { manager.deleteRule(id: $0) }
                }
            }
        } header: {
            HStack {
                Text(NSLocalizedString("Quick Inject Rules", comment: ""))
                if !displayedRules.isEmpty {
                    Spacer()
                    Text("\(displayedRules.count)")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                }
            }
        } footer: {
            if !displayedRules.isEmpty {
                Text(NSLocalizedString("Already-injected files are remembered by SHA-256 hash so they will never repeat. Swipe left to delete.", comment: ""))
                    .font(.caption)
            }
        }
    }

    private func ruleRow(_ rule: AutoInjectRule) -> some View {
        let isBusy = manager.isScanning || manager.isInjecting
        let trimmedPath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let isActionDisabled = isBusy || trimmedPath.isEmpty
        let hasRecordedHistory = !rule.injectedHashes.isEmpty || !rule.injectedHashesByBid.isEmpty
        let trimmedPattern = rule.filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            // Top: Tappable Header (Icon + Name/Path -> Edit) + Toggle
            HStack(alignment: .center, spacing: 11) {
                Button {
                    activeSheet = .editRule(rule)
                } label: {
                    HStack(alignment: .center, spacing: 11) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(rule.isEnabled ? Color.accentColor.opacity(0.14) : Color(UIColor.tertiarySystemFill))
                                .frame(width: 36, height: 36)
                            Image(systemName: rule.sourceKind == .file ? "doc.fill" : "folder.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(rule.isEnabled ? .accentColor : .secondary)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.displayName)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundColor(rule.isEnabled ? .primary : .secondary)
                                .lineLimit(1)

                            Text(trimmedPath.isEmpty
                                ? NSLocalizedString("No folder selected", comment: "")
                                : trimmedPath)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())

                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { _ in manager.toggleRuleEnabled(id: rule.id) }
                ))
                .labelsHidden()
            }

            // Middle: Structured chips (match pattern + auto-open tag)
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: QuickInjectSymbols.filter)
                        .font(.system(size: 10, weight: .semibold))
                    Text(trimmedPattern.isEmpty
                        ? NSLocalizedString("All Plug-Ins", comment: "")
                        : trimmedPattern)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(UIColor.tertiarySystemFill))
                )

                if rule.relaunchAfterInject {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 10, weight: .semibold))
                        Text(NSLocalizedString("Auto Open", comment: ""))
                            .font(.caption2)
                            .fontWeight(.medium)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                    )
                }

                Spacer(minLength: 0)
            }

            // Target apps (when viewing all apps or multi-target rule)
            if focusApp == nil || showAllRulesWhenFocused || rule.targetBundleIDs.count > 1 {
                if !rule.targetBundleIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(rule.targetBundleIDs, id: \.self) { bid in
                            targetAppBadgeRow(bid: bid)
                        }
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2)
                        Text(NSLocalizedString("Target: Auto-detect from .deb Filter", comment: ""))
                            .font(.caption2)
                    }
                    .foregroundColor(.accentColor)
                }
            }

            // Last status / error
            if let err = rule.lastErrorMessage, !err.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundColor(.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .lineLimit(2)
                }
            } else if let lastFile = rule.lastInjectedFileName, let lastDate = rule.lastInjectedDate {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundColor(.green)
                    Text(String(
                        format: NSLocalizedString("Last injected: %@ (%@)", comment: ""),
                        lastFile,
                        Self.relativeDateString(lastDate)
                    ))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
            }

            Divider()

            // Bottom clean action bar for narrow phones: primary Check & Inject + compact Force icon + trailing Edit
            HStack(spacing: 8) {
                Button {
                    manager.scanRule(
                        id: rule.id,
                        force: false,
                        preferredLaunchBundleID: focusApp?.bid
                    )
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(NSLocalizedString("Check & Inject", comment: ""))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isActionDisabled)
                .opacity(isActionDisabled ? 0.45 : 1)

                Button {
                    pendingAlert = .forceReinject(rule)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isActionDisabled)
                .opacity(isActionDisabled ? 0.45 : 1)
                .accessibilityLabel(NSLocalizedString("Force Re-inject", comment: ""))

                Spacer(minLength: 4)

                Button {
                    activeSheet = .editRule(rule)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                        Text(NSLocalizedString("Edit", comment: ""))
                            .font(.caption)
                            .fontWeight(.medium)
                            .lineLimit(1)
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button {
                manager.scanRule(
                    id: rule.id,
                    force: false,
                    preferredLaunchBundleID: focusApp?.bid
                )
            } label: {
                Label(NSLocalizedString("Check & Inject", comment: ""), systemImage: "bolt.fill")
            }
            .disabled(isActionDisabled)

            Button {
                pendingAlert = .forceReinject(rule)
            } label: {
                Label(NSLocalizedString("Force Re-inject", comment: ""), systemImage: "arrow.clockwise")
            }
            .disabled(isActionDisabled)

            Button {
                pendingAlert = .resetHistory(rule)
            } label: {
                Label(NSLocalizedString("Reset Injected Record", comment: ""), systemImage: "clock.arrow.circlepath")
            }
            .disabled(isBusy || !hasRecordedHistory)

            Button {
                activeSheet = .editRule(rule)
            } label: {
                Label(NSLocalizedString("Edit Rule", comment: ""), systemImage: "pencil")
            }

            Button {
                manager.deleteRule(id: rule.id)
            } label: {
                Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
            }
        }
    }

    private func targetAppBadgeRow(bid: String) -> some View {
        let app = appList.application(for: bid)
        return HStack(spacing: 6) {
            if let app {
                Image(uiImage: app.alternateIcon ?? app.icon ?? UIImage())
                    .resizable()
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(app.name)
                    .font(.caption)
                    .fontWeight(.medium)
                Text("(\(bid))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            } else {
                Image(systemName: QuickInjectSymbols.missingApp)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(bid)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - History Entry

    private var historyLinkSection: some View {
        Section {
            NavigationLink {
                QuickInjectHistoryView()
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.12))
                            .frame(width: 30, height: 30)
                        Image(systemName: "clock.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }

                    Text(NSLocalizedString("Injection History", comment: ""))
                        .font(.subheadline)
                        .fontWeight(.medium)

                    Spacer()

                    if !manager.history.isEmpty {
                        Text("\(manager.history.count)")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    static func relativeDateString(_ date: Date) -> String {
        relativeFormatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Injection History View

struct QuickInjectHistoryView: View {
    private enum PendingAlert: Identifiable {
        case confirmClear
        case logUnavailable

        var id: String {
            switch self {
            case .confirmClear: return "clear"
            case .logUnavailable: return "log-missing"
            }
        }
    }

    @ObservedObject private var manager = AutoInjectManager.shared
    @State private var viewingLogURL: URLIdentifiable?
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var existingLogRecordIDs: Set<UUID> = []
    @State private var copiedRecordID: UUID?
    @State private var pendingAlert: PendingAlert?

    private static let logCheckQueue = DispatchQueue(
        label: "wiki.qaq.TrollFools.quickInject.historyLogCheck",
        qos: .utility
    )

    var body: some View {
        List {
            if manager.history.isEmpty {
                Text(NSLocalizedString("No injection records yet.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(manager.history) { record in
                    historyRow(record)
                }
            }
        }
        .listStyle(InsetGroupedListStyle())
        .navigationTitle(NSLocalizedString("Injection History", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !manager.history.isEmpty {
                    Button(NSLocalizedString("Clear", comment: "")) {
                        pendingAlert = .confirmClear
                    }
                }
            }
        }
        .onAppear {
            refreshLogAvailability(for: manager.history)
        }
        .onChange(of: manager.history) { updated in
            refreshLogAvailability(for: updated)
        }
        .sheet(item: $viewingLogURL) { item in
            LogsView(url: item.url)
        }
        .alert(item: $pendingAlert) { item in
            switch item {
            case .confirmClear:
                return Alert(
                    title: Text(NSLocalizedString("Clear Injection History?", comment: "")),
                    message: Text(NSLocalizedString("This removes all saved Quick Inject records and their persisted logs.", comment: "")),
                    primaryButton: .destructive(Text(NSLocalizedString("Clear", comment: ""))) {
                        manager.clearHistory()
                    },
                    secondaryButton: .cancel()
                )
            case .logUnavailable:
                return Alert(
                    title: Text(NSLocalizedString("Log Unavailable", comment: "")),
                    message: Text(NSLocalizedString("The log file for this record is no longer on disk.", comment: "")),
                    dismissButton: .default(Text(NSLocalizedString("OK", comment: "")))
                )
            }
        }
    }

    private func historyRow(_ record: AutoInjectRecord) -> some View {
        let isExpanded = expandedRecordIDs.contains(record.id)
        let hasLog = record.logFilePath != nil && existingLogRecordIDs.contains(record.id)

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: record.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundColor(record.success ? .green : .red)
                        .font(.system(size: 16, weight: .semibold))
                    Text(record.fileName)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .lineLimit(isExpanded ? nil : 1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(AutoInjectView.relativeDateString(record.date))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                if let ruleName = record.ruleName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !ruleName.isEmpty
                {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10, weight: .medium))
                        Text(ruleName)
                            .font(.caption2)
                            .fontWeight(.medium)
                            .lineLimit(1)
                    }
                    .foregroundColor(.secondary)
                }

                HStack(spacing: 6) {
                    Text(record.targetAppName)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(UIColor.tertiarySystemFill))
                        )

                    Text(record.targetBid)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Text(record.message)
                    .font(.caption)
                    .foregroundColor(record.success ? .secondary : .red)
                    .lineLimit(isExpanded ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if isExpanded {
                        expandedRecordIDs.remove(record.id)
                    } else {
                        expandedRecordIDs.insert(record.id)
                    }
                }
            }

            if hasLog || isExpanded {
                HStack(spacing: 8) {
                    if hasLog, let logPath = record.logFilePath {
                        Button {
                            openLogIfPresent(path: logPath, recordID: record.id)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "note.text")
                                    .font(.caption2)
                                Text(NSLocalizedString("View Logs", comment: ""))
                                    .font(.caption2)
                                    .fontWeight(.medium)
                            }
                            .foregroundColor(.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    if isExpanded {
                        Button {
                            copyMessage(for: record)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copiedRecordID == record.id ? "checkmark" : "doc.on.doc")
                                    .font(.caption2)
                                Text(copiedRecordID == record.id
                                    ? NSLocalizedString("Copied", comment: "")
                                    : NSLocalizedString("Copy Message", comment: ""))
                                    .font(.caption2)
                                    .fontWeight(.medium)
                            }
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                copyMessage(for: record)
            } label: {
                Label(NSLocalizedString("Copy Message", comment: ""), systemImage: "doc.on.doc")
            }

            if hasLog, let logPath = record.logFilePath {
                Button {
                    openLogIfPresent(path: logPath, recordID: record.id)
                } label: {
                    Label(NSLocalizedString("View Logs", comment: ""), systemImage: "note.text")
                }
            }
        }
    }

    private func copyMessage(for record: AutoInjectRecord) {
        let header = [record.ruleName, record.fileName, "\(record.targetAppName) (\(record.targetBid))"]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        UIPasteboard.general.string = "\(header)\n\(record.message)"
        copiedRecordID = record.id
        let copiedID = record.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if copiedRecordID == copiedID {
                copiedRecordID = nil
            }
        }
    }

    private func openLogIfPresent(path: String, recordID: UUID) {
        Self.logCheckQueue.async {
            let exists = FileManager.default.fileExists(atPath: path)
            DispatchQueue.main.async {
                if exists {
                    viewingLogURL = URLIdentifiable(url: URL(fileURLWithPath: path))
                } else {
                    existingLogRecordIDs.remove(recordID)
                    pendingAlert = .logUnavailable
                }
            }
        }
    }

    private func refreshLogAvailability(for records: [AutoInjectRecord]) {
        let pairs: [(UUID, String)] = records.compactMap { record in
            guard let path = record.logFilePath, !path.isEmpty else { return nil }
            return (record.id, path)
        }
        Self.logCheckQueue.async {
            var present = Set<UUID>()
            let fm = FileManager.default
            for (id, path) in pairs where fm.fileExists(atPath: path) {
                present.insert(id)
            }
            DispatchQueue.main.async {
                existingLogRecordIDs = present
            }
        }
    }
}

// MARK: - Rule Editor (Streamlined with Inline Folder Validation)

struct AutoInjectRuleEditorView: View {
    private enum PendingAlert: Identifiable {
        case confirmResetHistory

        var id: String { "reset" }
    }

    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject var appList: AppListModel
    @ObservedObject private var manager = AutoInjectManager.shared

    @State private var rule: AutoInjectRule
    let isNew: Bool

    @State private var isFolderPickerPresented = false
    @State private var isAppPickerPresented = false
    @State private var bookmarkedCanonicalPath: String?
    @State private var bookmarkCreationError: String?
    @State private var previewInfo: AutoInjectManager.FolderPreviewInfo?
    @State private var isLoadingPreview = false
    @State private var previewDebounceWorkItem: DispatchWorkItem?
    @State private var previewRequestID = UUID()
    @State private var pendingAlert: PendingAlert?

    init(initialRule: AutoInjectRule, isNew: Bool) {
        _rule = State(initialValue: initialRule)
        self.isNew = isNew
        let initialBookmarkCanon: String? = {
            guard initialRule.bookmarkData != nil else { return nil }
            return AutoInjectManager.resolvedBookmarkCanonicalPath(from: initialRule.bookmarkData)
                ?? AutoInjectManager.canonicalPath(for: initialRule.sourcePath)
        }()
        _bookmarkedCanonicalPath = State(initialValue: initialBookmarkCanon)
    }

    private var canSave: Bool {
        !rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var recordedHistoryCount: Int {
        if !rule.injectedHashes.isEmpty {
            return rule.injectedHashes.count
        }
        return Set(rule.injectedHashesByBid.values.flatMap { $0 }).count
    }

    private var showsAutoDebWarning: Bool {
        guard rule.targetBundleIDs.isEmpty,
              let preview = previewInfo,
              preview.isAccessible,
              !preview.matchedFiles.isEmpty,
              !preview.hasDebFiles
        else {
            return false
        }
        return true
    }

    var body: some View {
        NavigationView {
            Form {
                // 1. Folder / File Path
                Section {
                    Button {
                        isFolderPickerPresented = true
                    } label: {
                        Label(NSLocalizedString("Select Folder from Files…", comment: ""), systemImage: "folder.badge.plus")
                    }

                    TextField("/var/mobile/Documents/debs", text: $rule.sourcePath)
                        .font(.system(.footnote, design: .monospaced))
                        .disableAutocorrection(true)
                        .autocapitalization(.none)

                    if let bookmarkCreationError, !bookmarkCreationError.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(.orange)
                                .padding(.top, 1)
                            Text(String(
                                format: NSLocalizedString("Bookmark unavailable (using path instead): %@", comment: ""),
                                bookmarkCreationError
                            ))
                            .font(.caption)
                            .foregroundColor(.orange)
                        }
                    }
                } header: {
                    Text(rule.sourceKind == .file
                        ? NSLocalizedString("Plug-In File Path", comment: "")
                        : NSLocalizedString("Plug-In Folder Path", comment: ""))
                } footer: {
                    Text(NSLocalizedString("Pick a folder from Files (local / SMB / iCloud) or type a path directly.", comment: ""))
                }

                // 2. Name Matching
                Section {
                    TextField(NSLocalizedString("Optional keyword or wildcard (e.g. WCRefine, MyTweak)", comment: ""), text: $rule.filenamePattern)
                        .disableAutocorrection(true)
                        .autocapitalization(.none)
                } header: {
                    Text(NSLocalizedString("Filename Match", comment: ""))
                } footer: {
                    Text(NSLocalizedString("Leave blank to match all deb / dylib / zip / framework / bundle plug-ins in the folder. Separate multiple keywords with commas. If 1 new file matches, 1 is injected; if multiple match, all are injected together.", comment: ""))
                }

                // 3. Inline Folder Preview & Validation
                if !rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    previewSection
                }

                // 4. Target Apps
                Section {
                    Button {
                        isAppPickerPresented = true
                    } label: {
                        HStack {
                            Label(NSLocalizedString("Select Target Apps", comment: ""), systemImage: QuickInjectSymbols.selectApps)
                            Spacer()
                            Text(rule.targetBundleIDs.isEmpty
                                ? NSLocalizedString("Auto (.deb)", comment: "")
                                : "\(rule.targetBundleIDs.count)")
                                .foregroundColor(.secondary)
                        }
                    }

                    if showsAutoDebWarning {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundColor(.orange)
                                .padding(.top, 1)
                            Text(NSLocalizedString("Auto (.deb) target detection only works with .deb packages. Please select a target app for .dylib / .zip / .framework / .bundle plug-ins.", comment: ""))
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }

                    ForEach(rule.targetBundleIDs, id: \.self) { bid in
                        HStack(spacing: 8) {
                            if let app = appList.application(for: bid) {
                                Image(uiImage: app.alternateIcon ?? app.icon ?? UIImage())
                                    .resizable()
                                    .frame(width: 24, height: 24)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name).font(.subheadline)
                                    Text(bid)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.secondary)
                                }
                            } else {
                                Text(bid)
                                    .font(.system(.caption, design: .monospaced))
                            }
                            Spacer()
                            Button {
                                rule.targetBundleIDs.removeAll { $0 == bid }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(BorderlessButtonStyle())
                        }
                    }
                } header: {
                    Text(NSLocalizedString("Target Application", comment: ""))
                }

                // 5. Options
                Section {
                    TextField(NSLocalizedString("Rule Name (Optional)", comment: ""), text: $rule.name)
                    Toggle(NSLocalizedString("Replace Existing Same-Name Plug-Ins", comment: ""), isOn: $rule.replaceExisting)
                    Toggle(NSLocalizedString("Open Target App After Inject", comment: ""), isOn: $rule.relaunchAfterInject)
                } header: {
                    Text(NSLocalizedString("Options", comment: ""))
                }

                if !isNew && recordedHistoryCount > 0 {
                    Section {
                        Button {
                            pendingAlert = .confirmResetHistory
                        } label: {
                            Label(
                                String(format: NSLocalizedString("Reset Injected Record (%d item(s))", comment: ""), recordedHistoryCount),
                                systemImage: "clock.arrow.circlepath"
                            )
                            .foregroundColor(.orange)
                        }
                    }
                }
            }
            .listStyle(InsetGroupedListStyle())
            .navigationTitle(isNew
                ? NSLocalizedString("New Quick Inject Rule", comment: "")
                : NSLocalizedString("Edit Quick Inject Rule", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(NSLocalizedString("Cancel", comment: "")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(NSLocalizedString("Save", comment: "")) {
                        // Preserve `rule.sourceKind` (e.g., legacy `.file` rules stay `.file` unless user picked a folder).
                        manager.upsertRule(rule)
                        presentationMode.wrappedValue.dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .onAppear {
                scheduleFolderPreview(immediate: true)
            }
            .onDisappear {
                previewDebounceWorkItem?.cancel()
                previewDebounceWorkItem = nil
            }
            .onChange(of: rule.sourcePath) { newValue in
                let newCanon = AutoInjectManager.canonicalPath(for: newValue)
                if let bookmarkedCanonicalPath, newCanon != bookmarkedCanonicalPath {
                    rule.bookmarkData = nil
                    self.bookmarkedCanonicalPath = nil
                    bookmarkCreationError = nil
                }
                scheduleFolderPreview(immediate: false)
            }
            .onChange(of: rule.filenamePattern) { _ in
                scheduleFolderPreview(immediate: false)
            }
            .sheet(isPresented: $isFolderPickerPresented) {
                AutoInjectDocumentPicker(mode: .folder) { url, bookmark, bookmarkError in
                    let standardizedPath = url.standardizedFileURL.path
                    let canonical = AppUpdateRestoreEngine.canonicalPath(for: url)
                    rule.sourceKind = .folder
                    rule.sourcePath = standardizedPath
                    rule.bookmarkData = bookmark
                    bookmarkedCanonicalPath = bookmark != nil ? canonical : nil
                    bookmarkCreationError = bookmarkError
                    if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if rule.targetBundleIDs.count == 1,
                           let targetBid = rule.targetBundleIDs.first,
                           let app = appList.application(for: targetBid)
                        {
                            rule.name = "\(app.name) · \(url.lastPathComponent)"
                        } else {
                            rule.name = url.lastPathComponent
                        }
                    }
                    scheduleFolderPreview(immediate: true)
                }
            }
            .sheet(isPresented: $isAppPickerPresented) {
                QuickInjectAppPickerView(selectedBundleIDs: $rule.targetBundleIDs)
                    .environmentObject(appList)
            }
            .alert(item: $pendingAlert) { _ in
                Alert(
                    title: Text(NSLocalizedString("Reset Injected Record?", comment: "")),
                    message: Text(String(
                        format: NSLocalizedString("Clears remembered file hashes for \"%@\" so existing matching plug-ins will be treated as new on the next check.", comment: ""),
                        rule.displayName
                    )),
                    primaryButton: .destructive(Text(NSLocalizedString("Reset Injected Record", comment: ""))) {
                        rule.resetInjectedHistory()
                        scheduleFolderPreview(immediate: true)
                    },
                    secondaryButton: .cancel()
                )
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }

    private var previewSection: some View {
        Section {
            HStack(spacing: 8) {
                if isLoadingPreview {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle())
                        .scaleEffect(0.8)
                    Text(NSLocalizedString("Checking folder…", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else if let preview = previewInfo {
                    if preview.isAccessible {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.green)
                        Text(NSLocalizedString("Accessible", comment: ""))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.green)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.red)
                        Text(NSLocalizedString("Inaccessible", comment: ""))
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.red)
                    }
                } else {
                    Text(NSLocalizedString("Waiting to check…", comment: ""))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: rule.bookmarkData != nil ? "bookmark.fill" : "folder")
                        .font(.system(size: 10, weight: .semibold))
                    Text(rule.bookmarkData != nil
                        ? NSLocalizedString("Files / SMB Bookmark", comment: "")
                        : NSLocalizedString("Local Path", comment: ""))
                        .font(.caption2)
                        .fontWeight(.medium)
                }
                .foregroundColor(rule.bookmarkData != nil ? .accentColor : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule().fill(rule.bookmarkData != nil
                        ? Color.accentColor.opacity(0.12)
                        : Color(UIColor.tertiarySystemFill))
                )
            }

            if let preview = previewInfo {
                if let err = preview.errorMessage, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                } else if preview.matchedFiles.isEmpty {
                    Text(preview.totalVisibleItems == 0
                        ? NSLocalizedString("Folder is empty.", comment: "")
                        : String(
                            format: NSLocalizedString("No matching plug-ins (%d item(s) in folder).", comment: ""),
                            preview.totalVisibleItems
                        ))
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(String(
                            format: NSLocalizedString("Matched %d plug-in file(s)", comment: ""),
                            preview.matchedFiles.count
                        ))
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)

                        ForEach(Array(preview.matchedFiles.prefix(5)), id: \.self) { fileName in
                            HStack(spacing: 5) {
                                Image(systemName: "doc")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                Text(fileName)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        if preview.matchedFiles.count > 5 {
                            Text(String(
                                format: NSLocalizedString("+%d more file(s)", comment: ""),
                                preview.matchedFiles.count - 5
                            ))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text(NSLocalizedString("Folder Preview", comment: ""))
        }
    }

    private func scheduleFolderPreview(immediate: Bool) {
        previewDebounceWorkItem?.cancel()
        previewDebounceWorkItem = nil

        let trimmedPath = rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            previewInfo = nil
            isLoadingPreview = false
            return
        }

        let requestID = UUID()
        previewRequestID = requestID
        isLoadingPreview = true

        let pathSnapshot = trimmedPath
        let bookmarkSnapshot = rule.bookmarkData
        let patternSnapshot = rule.filenamePattern
        let ruleSnapshot = rule

        let workItem = DispatchWorkItem {
            manager.previewFolder(
                sourcePath: pathSnapshot,
                bookmarkData: bookmarkSnapshot,
                pattern: patternSnapshot,
                rule: ruleSnapshot
            ) { info in
                guard previewRequestID == requestID else { return }
                previewInfo = info
                isLoadingPreview = false
            }
        }

        previewDebounceWorkItem = workItem
        if immediate {
            DispatchQueue.main.async(execute: workItem)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
        }
    }
}

// MARK: - Target App Picker

struct QuickInjectAppPickerView: View {
    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject var appList: AppListModel
    @Binding var selectedBundleIDs: [String]
    @State private var searchText: String = ""

    private var filteredApps: [App] {
        let all = appList.allApplications
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.bid.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // Pinned search bar above the scrolling list
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(NSLocalizedString("Search app name or Bundle ID", comment: ""), text: $searchText)
                        .disableAutocorrection(true)
                        .autocapitalization(.none)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityLabel(NSLocalizedString("Clear", comment: ""))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(UIColor.tertiarySystemFill))
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(UIColor.systemGroupedBackground))

                Divider()

                List {
                    ForEach(filteredApps, id: \.bid) { app in
                        let isSelected = selectedBundleIDs.contains(app.bid)
                        Button {
                            if isSelected {
                                selectedBundleIDs.removeAll { $0 == app.bid }
                            } else {
                                selectedBundleIDs.append(app.bid)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(uiImage: app.alternateIcon ?? app.icon ?? UIImage())
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name)
                                        .font(.subheadline)
                                        .foregroundColor(.primary)
                                    Text(app.bid)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(isSelected ? .accentColor : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
                .listStyle(InsetGroupedListStyle())
            }
            .navigationTitle(NSLocalizedString("Select Target Apps", comment: ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(NSLocalizedString("Done", comment: "")) {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
    }
}

// MARK: - System Files Folder Picker

struct AutoInjectDocumentPicker: UIViewControllerRepresentable {
    enum Mode {
        case folder
        case pluginFile
    }

    let mode: Mode
    let onPick: (URL, Data?, String?) -> Void

    init(mode: Mode, onPick: @escaping (URL, Data?, String?) -> Void) {
        self.mode = mode
        self.onPick = onPick
    }

    init(mode: Mode, onPick: @escaping (URL, Data?) -> Void) {
        self.mode = mode
        self.onPick = { url, data, _ in
            onPick(url, data)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let contentTypes: [UTType]
        switch mode {
        case .folder:
            contentTypes = [.folder]
        case .pluginFile:
            contentTypes = [
                UTType(filenameExtension: "deb"),
                UTType(filenameExtension: "dylib"),
                .zip,
                .bundle,
                .framework,
                .package,
                .data,
            ].compactMap { $0 }
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL, Data?, String?) -> Void

        init(onPick: @escaping (URL, Data?, String?) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            var bookmark: Data?
            var bookmarkError: String?
            do {
                bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                bookmarkError = error.localizedDescription
            }
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
            onPick(url, bookmark, bookmarkError)
        }
    }
}
