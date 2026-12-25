//
//  SuccessView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import SwiftUI

struct SuccessView: View {

    let title: String
    let subtitle: String?
    let logFileURL: URL?
    let rememberedRuleIDs: [UUID]
    let targetBid: String?
    let targetAppName: String?

    @State private var isLogsPresented = false

    init(
        title: String,
        subtitle: String?,
        logFileURL: URL?,
        rememberedRuleIDs: [UUID] = [],
        targetBid: String? = nil,
        targetAppName: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.logFileURL = logFileURL
        self.rememberedRuleIDs = rememberedRuleIDs
        self.targetBid = targetBid
        self.targetAppName = targetAppName
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.green)

                    Text(title)
                        .font(.title)
                        .bold()

                    if let subtitle {
                        Text(subtitle)
                            .font(.title3)
                            .foregroundColor(.secondary)
                    }

                    if let targetBid {
                        Button {
                            AutoInjectManager.shared.openApplication(bundleID: targetBid)
                        } label: {
                            Label(
                                targetAppName.map { String(format: NSLocalizedString("Open %@", comment: ""), $0) }
                                    ?? NSLocalizedString("Open App", comment: ""),
                                systemImage: "arrow.up.forward.app.fill"
                            )
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.accentColor))
                        }
                    }

                    if logFileURL != nil {
                        Button {
                            isLogsPresented = true
                        } label: {
                            Label(NSLocalizedString("View Logs", comment: ""),
                                  systemImage: "note.text")
                        }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                .multilineTextAlignment(.center)
            }
        }
        .sheet(isPresented: $isLogsPresented) {
            if let logFileURL {
                LogsView(url: logFileURL)
            }
        }
    }
}

#Preview {
    SuccessView(
        title: "Hello, World!",
        subtitle: nil,
        logFileURL: nil
    )
}
