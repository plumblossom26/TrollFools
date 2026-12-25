//
//  LogsView.swift
//  TrollFools
//
//  Created by 82Flex on 2025/1/14.
//

import SwiftUI
import UIKit

struct LogsView: UIViewControllerRepresentable {

    let url: URL

    typealias UIViewControllerType = UINavigationController

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let viewController = StripedTextTableViewController(path: url.path)

        viewController.delegate = context.coordinator
        viewController.autoReload = false
        viewController.maximumNumberOfRows = 1000
        viewController.maximumNumberOfLines = 20
        viewController.reversed = true
        viewController.allowDismissal = true
        viewController.allowTrash = false
        viewController.allowSearch = true
        viewController.allowShare = true
        viewController.allowMultiline = true
        viewController.pullToReload = false
        viewController.tapToCopy = true
        viewController.pressToCopy = true
        viewController.preserveEmptyLines = false
        viewController.removeDuplicates = true

        if let regex = try? NSRegularExpression(pattern: "^\\d{4}\\/\\d{2}\\/\\d{2} \\d{2}:\\d{2}:\\d{2}:\\d{3}  ") {
            viewController.rowPrefixRegularExpression = regex
        }

        let navController = UINavigationController(rootViewController: viewController)
        return navController
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {
        if let viewController = uiViewController.viewControllers.first as? StripedTextTableViewController,
           viewController.entryPath != url.path
        {
            viewController.reload(withPath: url.path)
        }
    }

    final class Coordinator: NSObject, StripedTextTableViewControllerDelegate {
        private weak var toastView: UIView?
        private var hideWorkItem: DispatchWorkItem?

        func stripedTextTableViewRowDidCopy(
            _ controller: StripedTextTableViewController,
            withText text: String
        ) {
            let feedback = UINotificationFeedbackGenerator()
            feedback.notificationOccurred(.success)

            guard let hostView = controller.navigationController?.view ?? controller.view else {
                return
            }

            hideWorkItem?.cancel()
            toastView?.removeFromSuperview()

            let pill = UIView()
            pill.translatesAutoresizingMaskIntoConstraints = false
            pill.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.96)
            pill.layer.cornerRadius = 18
            pill.layer.shadowColor = UIColor.black.cgColor
            pill.layer.shadowOpacity = 0.18
            pill.layer.shadowRadius = 10
            pill.layer.shadowOffset = CGSize(width: 0, height: 4)
            pill.isUserInteractionEnabled = false
            pill.alpha = 0

            let icon = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
            icon.tintColor = .systemGreen
            icon.contentMode = .scaleAspectFit

            let label = UILabel()
            label.text = NSLocalizedString("Copied", comment: "")
            label.font = UIFont.preferredFont(forTextStyle: .subheadline)
            label.textColor = .label

            let stack = UIStackView(arrangedSubviews: [icon, label])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 6

            pill.addSubview(stack)
            hostView.addSubview(pill)

            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
                stack.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
                stack.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
                stack.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -8),
                pill.centerXAnchor.constraint(equalTo: hostView.centerXAnchor),
                pill.bottomAnchor.constraint(equalTo: hostView.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            ])

            toastView = pill
            UIView.animate(withDuration: 0.18) {
                pill.alpha = 1
            }

            let workItem = DispatchWorkItem { [weak pill, weak self] in
                guard let pill else { return }
                UIView.animate(withDuration: 0.25, animations: {
                    pill.alpha = 0
                }, completion: { _ in
                    pill.removeFromSuperview()
                    if self?.toastView === pill {
                        self?.toastView = nil
                    }
                })
            }
            hideWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: workItem)
        }
    }
}
