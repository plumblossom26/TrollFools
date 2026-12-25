//
//  App+Ads.swift
//  TrollFools
//
//  Created by Rachel on 9/9/2025.
//

import Foundation
import UIKit

extension App {
    private struct AdvertisementDescriptor {
        let descriptionKey: String
        let nameKey: String
        let urlString: String
        let iconName: String
    }

    private static let advertisementDescriptors: [AdvertisementDescriptor] = [
        AdvertisementDescriptor(
            descriptionKey: "Record your phone calls like never before.",
            nameKey: "TrollRecorder",
            urlString: "https://havoc.app/package/trollrecorder",
            iconName: "tricon-default"
        ),
        AdvertisementDescriptor(
            descriptionKey: "Bringing back the most advanced system and security analysis tool.",
            nameKey: "Reveil",
            urlString: "https://havoc.app/package/reveil",
            iconName: "reveil-default"
        ),
        AdvertisementDescriptor(
            descriptionKey: "Full-Fledged Automation Framework for TrollStore.",
            nameKey: "XXTouch Elite TS",
            urlString: "https://havoc.app/package/xxtouchelitets",
            iconName: "elite-default"
        ),
        AdvertisementDescriptor(
            descriptionKey: "Fast, feature-rich VNC server for iOS: remote control made simple.",
            nameKey: "TrollVNC",
            urlString: "https://havoc.app/package/trollvnc",
            iconName: "vnc-default"
        ),
        AdvertisementDescriptor(
            descriptionKey: "Keep your everyday apps ready.",
            nameKey: "AutoRun",
            urlString: "https://havoc.app/package/autorun",
            iconName: "autorun-default"
        ),
    ]

    static let advertisementApp: App = {
        let descriptor = advertisementDescriptors.randomElement()!
        return App(
            bid: NSLocalizedString(descriptor.descriptionKey, comment: ""),
            name: NSLocalizedString(descriptor.nameKey, comment: ""),
            type: "System",
            teamID: "GXZ23M5TP2",
            url: URL(string: descriptor.urlString)!,
            alternateIcon: UIImage(named: descriptor.iconName),
            isAdvertisement: true
        )
    }()
}
