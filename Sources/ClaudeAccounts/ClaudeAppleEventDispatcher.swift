import AppKit
import Carbon
import CoreServices
import Foundation

/// Sends a Claude URL event to one already-running Claude process by PID.
/// This deliberately avoids Launch Services' default URL-handler selection.
enum ClaudeAppleEventDispatcher {
    enum DispatchError: LocalizedError {
        case invalidCallbackURL
        case invalidProcessIdentifier

        var errorDescription: String? {
            switch self {
            case .invalidCallbackURL:
                return "Only claude:// callback URLs can be dispatched."
            case .invalidProcessIdentifier:
                return "The selected Claude process is no longer available."
            }
        }
    }

    static func makeURLAppleEvent(_ url: URL, processIdentifier: pid_t) throws -> NSAppleEventDescriptor {
        guard url.scheme?.caseInsensitiveCompare("claude") == .orderedSame else {
            throw DispatchError.invalidCallbackURL
        }
        guard processIdentifier > 0 else {
            throw DispatchError.invalidProcessIdentifier
        }

        let target = NSAppleEventDescriptor(processIdentifier: processIdentifier)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass),
            eventID: AEEventID(kAEGetURL),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(
            NSAppleEventDescriptor(string: url.absoluteString),
            forKeyword: AEKeyword(keyDirectObject)
        )
        return event
    }

    static func send(_ url: URL, to processIdentifier: pid_t) throws {
        let event = try makeURLAppleEvent(url, processIdentifier: processIdentifier)
        // canInteract permits macOS to show its Automation consent prompt. No reply is
        // requested because URL handlers are not required to return an application reply.
        _ = try event.sendEvent(options: [.noReply, .canInteract], timeout: 10)

        // Bring the exact selected process forward without asking Launch Services to
        // resolve the claude:// scheme again.
        _ = NSRunningApplication(processIdentifier: processIdentifier)?
            .activate(options: [.activateIgnoringOtherApps])
    }
}
