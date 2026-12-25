//
//  CmdEject.swift
//  TrollFools
//
//  Created by Rachel on 10/3/2025.
//

import ArgumentParser
import Foundation

struct CmdEject: ParsableCommand {
    static var configuration = CommandConfiguration(
        commandName: "eject",
        abstract: "Eject plugins from the specified application."
    )

    @Argument(help: "The bundle identifier of the application.")
    var bundleIdentifier: String

    @Option(name: [.customLong("path"), .customShort("p")], help: "The path of the plugin.")
    var pluginPath: String?

    @Flag(name: [.customLong("all")], help: "Eject all plugins.")
    var ejectAll: Bool = false

    func validate() throws {
        if ejectAll && pluginPath != nil {
            throw ArgumentParser.ValidationError(
                "The --all flag and --path option cannot be used at the same time."
            )
        }
        if !ejectAll && pluginPath == nil {
            throw ArgumentParser.ValidationError(
                "Either --all flag or --path option must be specified."
            )
        }
    }

    func run() throws {
        guard let app = LSApplicationProxy(forIdentifier: bundleIdentifier),
              let bundleURL = app.bundleURL()
        else {
            throw ArgumentParser.ValidationError("The specified application does not exist.")
        }

        let injector = try InjectorV3(bundleURL, loggerType: .os)
        if injector.appID.isEmpty, let appID = app.applicationIdentifier() {
            injector.appID = appID
        }
        if injector.teamID.isEmpty {
            if let teamID = app.teamID(), !teamID.isEmpty {
                injector.teamID = teamID
            } else {
                injector.teamID = "0000000000"
            }
        }

        if let pluginPath {
            guard FileManager.default.fileExists(atPath: pluginPath) else {
                throw ArgumentParser.ValidationError("The specified plugin path is invalid.")
            }
            let pluginURL = URL(fileURLWithPath: pluginPath)
            try injector.eject([pluginURL], shouldDesist: true)
        } else if ejectAll {
            try injector.ejectAll(shouldDesist: true)
        } else {
            throw ArgumentParser.ValidationError("No plugin to eject.")
        }
    }
}
