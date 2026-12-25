//
//  PlugInCell.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import QuickLook
import SwiftUI

private let gDateFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    return formatter
}()

struct PlugInCell: View {
    @EnvironmentObject var ejectList: EjectListModel
    @Environment(\.verticalSizeClass) var verticalSizeClass

    @Binding var quickLookExport: URL?

    let plugIn: InjectedPlugIn
    let isProcessing: Bool
    let isInteractionDisabled: Bool
    let onToggle: (Bool) -> Void
    let onReplace: () -> Void
    let onInspect: () -> Void
    let onDelete: () -> Void

    init(
        _ plugIn: InjectedPlugIn,
        quickLookExport: Binding<URL?>,
        isProcessing: Bool,
        isInteractionDisabled: Bool = false,
        onToggle: @escaping (Bool) -> Void,
        onReplace: @escaping () -> Void,
        onInspect: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.plugIn = plugIn
        self.isProcessing = isProcessing
        self.isInteractionDisabled = isInteractionDisabled
        self.onToggle = onToggle
        self.onReplace = onReplace
        self.onInspect = onInspect
        self.onDelete = onDelete
        _quickLookExport = quickLookExport
    }

    @available(iOS 15, *)
    var highlightedName: AttributedString {
        let name = plugIn.url.lastPathComponent
        var attributedString = AttributedString(name)
        if let range = attributedString.range(
            of: ejectList.filter.searchKeyword,
            options: [.caseInsensitive, .diacriticInsensitive]
        ) {
            attributedString[range].foregroundColor = .accentColor
        }
        return attributedString
    }

    var iconName: String {
        switch plugIn.url.pathExtension.lowercased() {
        case "bundle":
            return "archivebox"
        case "dylib":
            return "bandage"
        case "framework":
            return "shippingbox"
        default:
            return "puzzlepiece"
        }
    }

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { plugIn.isEnabled },
            set: { newValue in
                guard newValue != plugIn.isEnabled else {
                    return
                }
                onToggle(newValue)
            }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onInspect) {
                HStack(spacing: 12) {
                    if verticalSizeClass == .compact {
                        Image(systemName: iconName)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 24, height: 24)
                            .foregroundColor(plugIn.isEnabled ? .accentColor : .secondary)
                            .accessibilityHidden(true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        if #available(iOS 15, *) {
                            Text(highlightedName)
                                .font(.headline)
                                .foregroundColor(plugIn.isEnabled ? .primary : .secondary)
                                .lineLimit(2)
                        } else {
                            Text(plugIn.url.lastPathComponent)
                                .font(.headline)
                                .foregroundColor(plugIn.isEnabled ? .primary : .secondary)
                                .lineLimit(2)
                        }

                        Text(gDateFormatter.string(from: plugIn.lastUsedAt))
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "info.circle")
                        .font(.subheadline)
                        .foregroundColor(Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(BorderlessButtonStyle())
            .disabled(isProcessing || isInteractionDisabled)

            if isProcessing {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle())
                    .frame(minWidth: 51, alignment: .trailing)
            } else {
                Toggle(isOn: toggleBinding) {
                    EmptyView()
                }
                .labelsHidden()
                .disabled(isInteractionDisabled)
                .accessibilityLabel(plugIn.url.lastPathComponent)
            }
        }
        .contextMenu {
            Button(action: onReplace) {
                Label(NSLocalizedString("Replace Plug-In", comment: ""), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(isProcessing || isInteractionDisabled)

            Button(action: onInspect) {
                Label(NSLocalizedString("View Dependencies", comment: ""), systemImage: "link")
            }

            if #available(iOS 16.4, *) {
                ShareLink(item: plugIn.url) {
                    Label(NSLocalizedString("Export", comment: ""), systemImage: "square.and.arrow.up")
                }
            } else {
                Button {
                    exportPlugIn()
                } label: {
                    Label(NSLocalizedString("Export", comment: ""), systemImage: "square.and.arrow.up")
                }
            }

            Button {
                openInFilza()
            } label: {
                if isFilzaInstalled {
                    Label(NSLocalizedString("Show in Filza", comment: ""), systemImage: "scope")
                } else {
                    Label(NSLocalizedString("Filza (URL Scheme) Not Installed", comment: ""), systemImage: "xmark.octagon")
                }
            }
            .disabled(!isFilzaInstalled)

            if #available(iOS 15, *) {
                Button(role: .destructive, action: onDelete) {
                    Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
                }
                .disabled(isProcessing || isInteractionDisabled)
            } else {
                Button(action: onDelete) {
                    Label(NSLocalizedString("Delete", comment: ""), systemImage: "trash")
                }
                .disabled(isProcessing || isInteractionDisabled)
            }
        }
    }

    private func exportPlugIn() {
        quickLookExport = plugIn.url
    }

    var isFilzaInstalled: Bool { ejectList.app.appList?.isFilzaInstalled ?? false }

    private func openInFilza() {
        ejectList.app.appList?.openInFilza(plugIn.url)
    }
}
