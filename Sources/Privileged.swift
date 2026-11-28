import Foundation

@MainActor
enum Privileged {
    static func setDisableSleep(_ enabled: Bool, helperState: HelperState, allowPrompt: Bool = true) async -> Bool {
        if helperState != .unresponsive, await HelperClient.shared.setDisableSleep(enabled) {
            return true
        }
        guard allowPrompt else { return false }
        return runAdmin(enabled)
    }

    static func setDisableSleepBlocking(_ enabled: Bool, helperState: HelperState) -> Bool {
        if helperState != .unresponsive, HelperClient.shared.setDisableSleepBlocking(enabled) {
            return true
        }
        return runAdmin(enabled)
    }

    private static func runAdmin(_ enabled: Bool) -> Bool {
        let source = "do shell script \"/usr/bin/pmset -a disablesleep \(enabled ? "1" : "0")\" with administrator privileges"
        guard let script = NSAppleScript(source: source) else { return false }
        var error: NSDictionary?
        script.executeAndReturnError(&error)
        return error == nil
    }
}
