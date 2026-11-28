import AppKit

@MainActor
enum Privileged {
    static func setDisableSleep(_ enabled: Bool, helperState: HelperState, allowPrompt: Bool = true) async -> Bool {
        if helperState != .unresponsive, await HelperClient.shared.setDisableSleep(enabled) {
            return true
        }
        guard allowPrompt else { return false }
        NSApp.activate()
        // The prompt blocks the main thread; without this pause the status menu is still closing and the password field gets no keyboard.
        try? await Task.sleep(for: .milliseconds(200))
        return runAdmin(enabled)
    }

    static func setDisableSleepBlocking(_ enabled: Bool, helperState: HelperState) -> Bool {
        if helperState != .unresponsive, HelperClient.shared.setDisableSleepBlocking(enabled) {
            return true
        }
        NSApp.activate()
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
