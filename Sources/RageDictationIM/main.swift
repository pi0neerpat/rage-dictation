import AppKit
import Carbon
import Darwin
import DictationCore
import InputMethodKit

@objc(RageDictationIMController)
final class RageDictationIMController: IMKInputController {
    private static weak var activeController: RageDictationIMController?
    private var forwardedKeys = Set<UInt16>()

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        Self.activeController = self
    }

    override func deactivateServer(_ sender: Any!) {
        forwardedKeys.removeAll()
        if Self.activeController === self {
            Self.activeController = nil
        }
        super.deactivateServer(sender)
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.flagsChanged, .keyDown, .keyUp]).rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        if Self.activeController == nil { Self.activeController = self }
        let kind: String
        switch event.type {
        case .flagsChanged:
            kind = "flagsChanged"
        case .keyDown:
            let chordModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .function]
            guard !event.isARepeat, !event.modifierFlags.intersection(chordModifiers).isEmpty else { return false }
            forwardedKeys.insert(event.keyCode)
            kind = "keyDown"
        case .keyUp:
            guard forwardedKeys.remove(event.keyCode) != nil else { return false }
            kind = "keyUp"
        default:
            return false
        }
        let info = InputMethodHotkeyNotification.userInfo(
            kind: kind, keyCode: event.keyCode, modifierFlags: UInt64(event.modifierFlags.rawValue),
            timestamp: event.timestamp
        )
        DistributedNotificationCenter.default().postNotificationName(
            InputMethodHotkeyNotification.name, object: nil, userInfo: info, deliverImmediately: true
        )
        return false
    }

    private func activeTextClient() -> (any IMKTextInput)? {
        client()
    }

    private func applyMarkedText(_ text: String) -> Bool {
        guard let client = activeTextClient() else { return false }
        let replacement = NSRange(location: NSNotFound, length: 0)
        if text.isEmpty {
            client.setMarkedText("" as NSString, selectionRange: NSRange(location: 0, length: 0), replacementRange: replacement)
            return true
        }
        let length = (text as NSString).length
        let fullRange = NSRange(location: 0, length: length)
        let rawAttrs = mark(forStyle: Int(kTSMHiliteSelectedRawText), at: fullRange) as? [NSAttributedString.Key: Any]
            ?? [.underlineStyle: NSUnderlineStyle.single.rawValue]
        let attributed = NSAttributedString(string: text, attributes: rawAttrs)
        client.setMarkedText(attributed, selectionRange: NSRange(location: length, length: 0), replacementRange: replacement)
        return true
    }

    private func commitText(_ text: String) -> Bool {
        guard let client = activeTextClient() else { return false }
        client.insertText(text as NSString, replacementRange: NSRange(location: NSNotFound, length: 0))
        return true
    }

    static func handleOnMain(_ command: InputMethodCommand) -> InputMethodResponse {
        guard let controller = activeController, controller.activeTextClient() != nil else {
            return InputMethodResponse(ok: command == .ping, activeClient: false, error: command == .ping ? nil : "No active text input client")
        }
        switch command {
        case .ping:
            return InputMethodResponse(ok: true, activeClient: true)
        case .marked(let text):
            let ok = controller.applyMarkedText(text)
            return InputMethodResponse(ok: ok, activeClient: ok)
        case .commit(let text):
            let ok = controller.commitText(text)
            return InputMethodResponse(ok: ok, activeClient: ok)
        case .clear:
            let ok = controller.applyMarkedText("")
            return InputMethodResponse(ok: ok, activeClient: ok)
        }
    }
}

signal(SIGPIPE, SIG_IGN)
let imkServer = IMKServer(
    name: InputMethodInstaller.connectionName,
    bundleIdentifier: InputMethodInstaller.bundleIdentifier
)
let ipcServer = InputMethodIPCServer { command in
    DispatchQueue.main.sync {
        RageDictationIMController.handleOnMain(command)
    }
}
do {
    try ipcServer.start()
} catch {
    NSLog("Rage Dictation IM IPC server failed to start: %@", error.localizedDescription)
}

let app = NSApplication.shared
withExtendedLifetime((imkServer, ipcServer)) {
    app.run()
}
