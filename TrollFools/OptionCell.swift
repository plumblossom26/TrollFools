//
//  OptionCell.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import SwiftUI

struct OptionCell: View {
    @Environment(\.verticalSizeClass) var verticalSizeClass

    let option: Option
    let detachCount: Int

    init(option: Option, detachCount: Int) {
        self.option = option
        self.detachCount = detachCount
    }

    var iconName: String {
        if #available(iOS 16, *) {
            return option == .attach ? "syringe" : "folder.badge.gear"
        } else {
            return option == .attach ? "tray.and.arrow.down" : "folder.badge.gear"
        }
    }

    var tintColor: Color {
        option == .attach ? Color(UIColor.systemGreen) : .accentColor
    }

    private var badgeText: String {
        detachCount > 99 ? "99+" : "\(detachCount)"
    }

    private var title: String {
        option == .attach
            ? NSLocalizedString("Inject", comment: "")
            : NSLocalizedString("Manage", comment: "")
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(tintColor.opacity(0.14))
                    .frame(width: 48, height: 48)

                Image(systemName: iconName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(tintColor)
            }
            .accessibilityHidden(true)

            Text(title)
                .font(.headline)
                .foregroundColor(.primary)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, verticalSizeClass == .compact ? 16 : 20)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
        )
        .overlay(
            badgeOverlay,
            alignment: .topTrailing
        )
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var badgeOverlay: some View {
        if option == .detach, detachCount > 0 {
            Text(badgeText)
                .font(.caption.weight(.semibold))
                .foregroundColor(tintColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(tintColor.opacity(0.14))
                )
                .padding(10)
                .accessibilityHidden(true)
        }
    }
}
