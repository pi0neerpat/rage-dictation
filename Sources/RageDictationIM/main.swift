import AppKit
import Carbon
import Darwin
import DictationCore
import InputMethodKit

@objc(RageDictationIMController)
final class RageDictationIMController: IMKInputController {
    private static weak var activeController: RageDictationIMController?

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        Self.activeController = self
    }

    override func deactivateServer(_ sender: Any!) {
        if Self.activeController === self {
            Self.activeController = nil
        }
        super.deactivateServer(sender)
    }

    // shortcut: IMK receives flagsChanged/keyDown only while a text client has focus; outside text fields without Accessibility, Input Monitoring or a custom Carbon shortcut is needed.
    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.flagsChanged, .keyDown]).rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        if event.type == .flagsChanged {
            let info = InputMethodHotkeyNotification.userInfo(
                kind: "flagsChanged",
                keyCode: event.keyCode,
                modifierFlags: UInt64(event.modifierFlags.rawValue)
            )
            DistributedNotificationCenter.default().postNotificationName(
                InputMethodHotkeyNotification.name,
                object: nil,
                userInfo: info,
                deliverImmediately: true
            )
        } else if event.type == .keyDown {
            let chordModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .function]
            if !event.modifierFlags.intersection(chordModifiers).isEmpty {
                let info = InputMethodHotkeyNotification.userInfo(
                    kind: "keyDown",
                    keyCode: event.keyCode,
                    modifierFlags: UInt64(event.modifierFlags.rawValue)
                )
                DistributedNotificationCenter.default().postNotificationName(
                    InputMethodHotkeyNotification.name,
                    object: nil,
                    userInfo: info,
                    deliverImmediately: true
                )
            }
        }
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
try? ipcServer.start()

let app = NSApplication.shared
withExtendedLifetime((imkServer, ipcServer)) {
    app.run()
}
