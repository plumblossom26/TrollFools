//
//  AutoInjectView.swift
//  TrollFools
//
//  Quick Inject (便捷注入) — Streamlined, strictly manual check & batch injection UI.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Status Banner

struct AutoInjectStatusBannerView: View {
    let banner: AutoInjectManager.StatusBanner
    let onOpenTarget: (() -> Void)?
    let onCancelLaunch: (() -> Void)?
    let onDismiss: () -> Void

    init(
        banner: AutoInjectManager.StatusBanner,
        onOpenTarget: (() -> Void)? = nil,
        onCancelLaunch: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.banner = banner
        self.onOpenTarget = onOpenTarget
        self.onCancelLaunch = onCancelLaunch
        self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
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
                        .lineLimit(1)

                    if let subtitle = banner.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundColor(banner.countdownSeconds != nil ? .accentColor : .secondary)
                            .lineLimit(2)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if banner.launchTarget != nil, banner.countdownSeconds == nil {
                        onOpenTarget?()
                    }
                }

                Spacer(minLength: 4)

                if banner.launchTarget != nil, banner.countdownSeconds == nil, let onOpenTarget {
                    Button(action: onOpenTarget) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.forward.app.fill")
                                .font(.caption2)
                            Text(NSLocalizedString("Open App", comment: ""))
                                .font(.caption)
                                .fontWeight(.semibold)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                if !banner.isRunning {
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color(UIColor.tertiarySystemFill)))
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }

            if banner.launchTarget != nil, banner.countdownSeconds != nil {
                HStack(spacing: 8) {
                    Spacer()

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
        case logViewer(URL)

        var id: String {
            switch self {
            case let .newRule(bid): return "new-\(bid ?? "any")"
            case let .editRule(rule): return "edit-\(rule.id.uuidString)"
            case let .quickPickFolder(app): return "pick-folder-\(app.bid)"
            case let .logViewer(url): return "log-\(url.path)"
            }
        }
    }

    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject var appList: AppListModel
    @ObservedObject private var manager = AutoInjectManager.shared

    let focusApp: App?

    @State private var activeSheet: ActiveSheet?
    @State private var showAllRulesWhenFocused = false

    init(focusApp: App? = nil) {
        self.focusApp = focusApp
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

    var body: some View {
        NavigationView {
            ZStack(alignment: .top) {
                Form {
                    if let focusApp {
                        focusAppHeaderSection(focusApp)
                    }

                    if !runnableDisplayedRuleIDs.isEmpty {
                        Section {
                            Button {
                                manager.manualCheckAndInjectAll(ruleIDs: runnableDisplayedRuleIDs, force: false)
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
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                            .listRowBackground(Color.clear)
                            .disabled(manager.isScanning || manager.isInjecting)
                        } footer: {
                            Text(NSLocalizedString("Manual only: scans the specified folder(s) and injects any new matching deb/dylib plug-ins (1 or multiple at once). Nothing runs automatically.", comment: ""))
                                .font(.caption)
                        }
                    }

                    rulesSection
                    historyLinkSection
                }

                if let banner = manager.activeBanner {
                    AutoInjectStatusBannerView(
                        banner: banner,
                        onOpenTarget: {
                            manager.openBannerTargetNow()
                        },
                        onCancelLaunch: {
                            manager.cancelPendingLaunch()
                        },
                        onDismiss: {
                            manager.dismissBanner()
                        }
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: manager.activeBanner?.id)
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
                    AutoInjectDocumentPicker(mode: .folder) { url, bookmark in
                        _ = manager.quickAddFolderRule(
                            for: app.bid,
                            appName: app.name,
                            folderURL: url,
                            bookmarkData: bookmark
                        )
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

                case let .logViewer(url):
                    LogsView(url: url)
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
            if focusApp != nil && manager.rules.count > displayedRules.count {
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
                        Text(NSLocalizedString("Add a folder path and optional name keyword (e.g. WCRefine). Tap Check & Inject whenever you want to inject new matching deb/dylib files.", comment: ""))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }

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
        let trimmedPattern = rule.filenamePattern.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            // Top: Icon + Name/Path + Toggle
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

                    Text(rule.sourcePath.isEmpty ? NSLocalizedString("No folder selected", comment: "") : rule.sourcePath)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { rule.isEnabled },
                    set: { _ in manager.toggleRuleEnabled(id: rule.id) }
                ))
                .labelsHidden()
            }

            // Middle: Structured chips (match pattern + auto-open tag)
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "line.3.horizontal.decrease")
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

            // Bottom action pill bar
            HStack(spacing: 8) {
                Button {
                    manager.scanRule(id: rule.id, force: false)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(NSLocalizedString("Check & Inject", comment: ""))
                            .font(.caption)
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.accentColor)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isBusy || rule.sourcePath.isEmpty)
                .opacity((isBusy || rule.sourcePath.isEmpty) ? 0.45 : 1)

                Button {
                    manager.scanRule(id: rule.id, force: true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .medium))
                        Text(NSLocalizedString("Force Re-inject", comment: ""))
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .foregroundColor(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color(UIColor.tertiarySystemFill)))
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isBusy || rule.sourcePath.isEmpty)
                .opacity((isBusy || rule.sourcePath.isEmpty) ? 0.45 : 1)

                Spacer(minLength: 0)

                Button {
                    activeSheet = .editRule(rule)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                        Text(NSLocalizedString("Edit", comment: ""))
                            .font(.caption)
                            .fontWeight(.medium)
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
                manager.scanRule(id: rule.id, force: false)
            } label: {
                Label(NSLocalizedString("Check & Inject", comment: ""), systemImage: "bolt.fill")
            }

            Button {
                manager.scanRule(id: rule.id, force: true)
            } label: {
                Label(NSLocalizedString("Force Re-inject", comment: ""), systemImage: "arrow.clockwise")
            }

            Button {
                manager.clearRuleInjectedHistory(id: rule.id)
            } label: {
                Label(NSLocalizedString("Reset Injected Record", comment: ""), systemImage: "clock.arrow.circlepath")
            }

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
                Image(systemName: "app.dashed")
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
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Injection History View

struct QuickInjectHistoryView: View {
    @ObservedObject private var manager = AutoInjectManager.shared
    @State private var viewingLogURL: URLIdentifiable?

    var body: some View {
        List {
            if manager.history.isEmpty {
                Text(NSLocalizedString("No injection records yet.", comment: ""))
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(manager.history) { record in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: record.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundColor(record.success ? .green : .red)
                                .font(.system(size: 16, weight: .semibold))
                            Text(record.fileName)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text(AutoInjectView.relativeDateString(record.date))
                                .font(.caption2)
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
                            .lineLimit(2)

                        if let logPath = record.logFilePath, FileManager.default.fileExists(atPath: logPath) {
                            Button {
                                viewingLogURL = URLIdentifiable(url: URL(fileURLWithPath: logPath))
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
                            .padding(.top, 2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle(NSLocalizedString("Injection History", comment: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !manager.history.isEmpty {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(NSLocalizedString("Clear", comment: "")) {
                        manager.clearHistory()
                    }
                }
            }
        }
        .sheet(item: $viewingLogURL) { item in
            LogsView(url: item.url)
        }
    }
}

// MARK: - Rule Editor (Streamlined)

struct AutoInjectRuleEditorView: View {
    @Environment(\.presentationMode) private var presentationMode
    @EnvironmentObject var appList: AppListModel
    @ObservedObject private var manager = AutoInjectManager.shared

    @State private var rule: AutoInjectRule
    let isNew: Bool

    @State private var isFolderPickerPresented = false
    @State private var isAppPickerPresented = false

    init(initialRule: AutoInjectRule, isNew: Bool) {
        _rule = State(initialValue: initialRule)
        self.isNew = isNew
    }

    private var canSave: Bool {
        !rule.sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationView {
            Form {
                // 1. Folder Path
                Section {
                    Button {
                        isFolderPickerPresented = true
                    } label: {
                        Label(NSLocalizedString("Select Folder from Files…", comment: ""), systemImage: "folder.badge.plus")
                    }

                    TextField(NSLocalizedString("/var/mobile/Documents/debs", comment: ""), text: $rule.sourcePath)
                        .font(.system(.footnote, design: .monospaced))
                        .disableAutocorrection(true)
                        .autocapitalization(.none)
                } header: {
                    Text(NSLocalizedString("Plug-In Folder Path", comment: ""))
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
                    Text(NSLocalizedString("Leave blank to match all deb/dylib/zip plug-ins in the folder. Separate multiple keywords with commas. If 1 new file matches, 1 is injected; if multiple match, all are injected together.", comment: ""))
                }

                // 3. Target Apps
                Section {
                    Button {
                        isAppPickerPresented = true
                    } label: {
                        HStack {
                            Label(NSLocalizedString("Select Target Apps", comment: ""), systemImage: "app.badge.checkmark")
                            Spacer()
                            Text(rule.targetBundleIDs.isEmpty
                                ? NSLocalizedString("Auto (.deb)", comment: "")
                                : "\(rule.targetBundleIDs.count)")
                                .foregroundColor(.secondary)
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

                // 4. Options
                Section {
                    TextField(NSLocalizedString("Rule Name (Optional)", comment: ""), text: $rule.name)
                    Toggle(NSLocalizedString("Replace Existing Same-Name Plug-Ins", comment: ""), isOn: $rule.replaceExisting)
                    Toggle(NSLocalizedString("Open Target App After Inject", comment: ""), isOn: $rule.relaunchAfterInject)
                } header: {
                    Text(NSLocalizedString("Options", comment: ""))
                }

                if !isNew && !rule.injectedHashes.isEmpty {
                    Section {
                        Button {
                            rule.resetInjectedHistory()
                        } label: {
                            Label(
                                String(format: NSLocalizedString("Reset Injected Record (%d item(s))", comment: ""), rule.injectedHashes.count),
                                systemImage: "clock.arrow.circlepath"
                            )
                            .foregroundColor(.orange)
                        }
                    }
                }
            }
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
                        rule.sourceKind = .folder
                        manager.upsertRule(rule)
                        presentationMode.wrappedValue.dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .sheet(isPresented: $isFolderPickerPresented) {
                AutoInjectDocumentPicker(mode: .folder) { url, bookmark in
                    rule.sourceKind = .folder
                    rule.sourcePath = url.standardizedFileURL.path
                    rule.bookmarkData = bookmark
                    if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        rule.name = url.lastPathComponent
                    }
                }
            }
            .sheet(isPresented: $isAppPickerPresented) {
                QuickInjectAppPickerView(selectedBundleIDs: $rule.targetBundleIDs)
                    .environmentObject(appList)
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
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
            List {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField(NSLocalizedString("Search app name or Bundle ID", comment: ""), text: $searchText)
                        .disableAutocorrection(true)
                        .autocapitalization(.none)
                }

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
                    }
                    .buttonStyle(PlainButtonStyle())
                }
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
    let onPick: (URL, Data?) -> Void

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
        let onPick: (URL, Data?) -> Void

        init(onPick: @escaping (URL, Data?) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
            onPick(url, bookmark)
        }
    }
}
