//
//  Execute.swift
//  TrollFools
//
//  Created by Lessica on 2024/7/19.
//

import CocoaLumberjackSwift
import Foundation

enum Execute {
    @discardableResult
    static func rootSpawn(
        binary: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        ddlog: DDLog = .sharedInstance
    ) throws -> AuxiliaryExecute.TerminationReason {
        let receipt = try rootSpawnWithOutputs(
            binary: binary,
            arguments: arguments,
            environment: environment,
            ddlog: ddlog
        )
        return receipt.terminationReason
    }

    static func rootSpawnWithOutputs(
        binary: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        ddlog: DDLog = .sharedInstance
    ) throws -> AuxiliaryExecute.ExecuteReceipt {
        let receipt = AuxiliaryExecute.spawn(
            command: binary,
            args: arguments,
            environment: environment.merging([
                "DISABLE_TWEAKS": "1",
            ], uniquingKeysWith: { $1 }),
            personaOptions: .init(uid: 0, gid: 0),
            ddlog: ddlog
        )
        if !receipt.stdout.isEmpty {
            DDLogVerbose("Process \(receipt.pid) output: \(receipt.stdout)", ddlog: ddlog)
        }
        if !receipt.stderr.isEmpty {
            DDLogVerbose("Process \(receipt.pid) error: \(receipt.stderr)", ddlog: ddlog)
        }
        return receipt
    }

    static func failureMessage(for command: String, receipt: AuxiliaryExecute.ExecuteReceipt) -> String {
        let baseMessage: String
        if let error = receipt.error {
            let reason = error.errorDescription ?? String(describing: error)
            baseMessage = "\(command): \(reason)"
        } else {
            switch receipt.terminationReason {
            case let .exit(code):
                baseMessage = String(format: NSLocalizedString("%@ exited with code %d", comment: ""), command, code)
            case let .uncaughtSignal(signal):
                baseMessage = String(format: NSLocalizedString("%@ terminated with signal %d", comment: ""), command, signal)
            }
        }

        let trimmedStderr = receipt.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStderr.isEmpty else {
            return baseMessage
        }
        return "\(baseMessage)\n\(trimmedStderr)"
    }

    static func throwCommandFailure(_ command: String, receipt: AuxiliaryExecute.ExecuteReceipt) throws -> Never {
        throw InjectorV3.Error.generic(failureMessage(for: command, receipt: receipt))
    }
}
