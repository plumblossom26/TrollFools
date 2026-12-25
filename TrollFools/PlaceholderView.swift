//
//  PlaceholderView.swift
//  TrollFools
//
//  Created by 82Flex on 3/17/25.
//

import SwiftUI

struct PlaceholderView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 48, weight: .light))
                .foregroundColor(.secondary)

            Text(NSLocalizedString("Select an Application", comment: ""))
                .font(.title3)
                .fontWeight(.semibold)
                .foregroundColor(.primary)

            Text(NSLocalizedString("Select an application to view details.", comment: ""))
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(32)
    }
}
