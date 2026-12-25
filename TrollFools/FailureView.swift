//
//  FailureView.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import SwiftUI
import UIKit

struct FailureView: View {

    let title: String
    let error: Error?
    let onRetry: (() -> Void)?

    init(
        title: String,
        error: Error?,
        onRetry: (() -> Void)? = nil
    ) {
        self.title = title
        self.error = error
        self.onRetry = onRetry
    }

    var logFileURL: URL? {
        (error as? NSError)?.userInfo[NSURLErrorKey] as? URL
    }

    @State private var isLogsPresented = false
    @State private var didCopyError = false
    @State private var copyResetWorkItem: DispatchWorkItem?

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.red)

                    Text(title)
                        .font(.title)
                        .bold()

                    if let error {
                        selectableErrorText(error.localizedDescription)
                            .font(.body)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 8)
                    }

                    VStack(spacing: 12) {
                        if let onRetry {
                            Button(action: onRetry) {
                                Label(NSLocalizedString("Retry", comment: ""),
                                      systemImage: "arrow.clockwise")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 24)
                                    .padding(.vertical, 10)
                                    .background(Capsule().fill(Color.accentColor))
                            }
                        }

                        if let error {
                            Button {
                                copyError(error.localizedDescription)
                            } label: {
                                Label(
                                    didCopyError
                                        ? NSLocalizedString("Copied", comment: "")
                                        : NSLocalizedString("Copy Error", comment: ""),
                                    systemImage: didCopyError ? "checkmark" : "doc.on.doc"
                                )
                                .foregroundColor(didCopyError ? .green : .accentColor)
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

    @ViewBuilder
    private func selectableErrorText(_ text: String) -> some View {
        if #available(iOS 15, *) {
            Text(text)
                .textSelection(.enabled)
        } else {
            Text(text)
        }
    }

    private func copyError(_ message: String) {
        UIPasteboard.general.string = message
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.easeOut(duration: 0.15)) {
            didCopyError = true
        }
        copyResetWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.2)) {
                didCopyError = false
            }
        }
        copyResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: workItem)
    }
}

#Preview {
    FailureView(
        title: "Hello, World!",
        error: nil
    )
}
