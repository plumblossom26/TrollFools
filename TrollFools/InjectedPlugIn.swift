//
//  InjectedPlugIn.swift
//  TrollFools
//
//  Created by 82Flex on 2024/10/30.
//

import Foundation

struct InjectedPlugIn: Equatable, Identifiable, Hashable {
    let id: String
    let url: URL
    let lastUsedAt: Date
    let isEnabled: Bool

    init(url: URL, isEnabled: Bool, lastUsedAt: Date? = nil) {
        self.id = url.absoluteString
        self.url = url
        self.lastUsedAt = lastUsedAt ?? Self.fileTimestamp(at: url)
        self.isEnabled = isEnabled
    }

    private static func fileTimestamp(at url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        if let modified = values?.contentModificationDate, let created = values?.creationDate {
            return max(modified, created)
        }
        return values?.contentModificationDate ?? values?.creationDate ?? Date()
    }
}
