// Settings ▸ General ▸ Open at login (0.12.1). macOS keeps the choice itself (System Settings ▸
// General ▸ Login Items), so it's asked for each time and never stored here.

import AppKit
import ServiceManagement

struct LoginItem {
    enum State: Equatable { case off, on, needsApproval }

    // Seams for tests: a test must never add itself to this Mac's login items.
    var state: () -> State = {
        switch SMAppService.mainApp.status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        default: return .off
        }
    }
    var turnOn: () throws -> Void = { try SMAppService.mainApp.register() }
    var turnOff: () throws -> Void = { try SMAppService.mainApp.unregister() }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Whether macOS started the app at login, from the event it was opened with.
    static func startedApp(_ event: NSAppleEventDescriptor?) -> Bool {
        event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}

extension BoomModel {
    func refreshLoginItem() {
        let state = loginItem.state()
        if state != loginItemState { loginItemState = state }
    }

    func setOpenAtLogin(_ on: Bool) {
        loginItemMessage = nil
        do { try on ? loginItem.turnOn() : loginItem.turnOff() } catch {
            // Waiting for the user's approval is an error to macOS; the page explains that by itself.
            if loginItem.state() != .needsApproval {
                loginItemMessage = "macOS couldn't \(on ? "add" : "remove") Sonic Boom: \(error.localizedDescription)"
            }
        }
        refreshLoginItem()
    }
}
