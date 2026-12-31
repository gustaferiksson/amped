import AppKit

let usage = """
usage: amped <command> [--json]

  status          Show what is on
  on | off        Same as the Amped control in Control Center
  awake on | off  Keep Awake only
  lid on | off    Keep Running While Locked only
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    try? FileHandle.standardError.write(contentsOf: Data("\(message)\n".utf8))
    exit(code)
}

func launchAmped() {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { fail("Could not find Amped.app.") }
    let app = executable.appending(path: "../../..").standardizedFileURL
    let open = try? Process.run(URL(filePath: "/usr/bin/open"), arguments: ["-g", app.path(percentEncoded: false)])
    open?.waitUntilExit()
    guard open?.terminationStatus == 0 else { fail("Could not open Amped.") }
}

func waitForAmped() -> FileHandle? {
    for _ in 0..<100 {
        if let connection = CommandSocket.open(connect) { return connection }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return nil
}

func send(_ command: Command) -> CommandReply {
    let connected = CommandSocket.open(connect)
    let isRunning = connected != nil || !NSRunningApplication.runningApplications(withBundleIdentifier: HelperConstants.appIdentifier).isEmpty
    if !isRunning, command == .status {
        let autoOff = UserDefaults(suiteName: HelperConstants.appIdentifier)?.bool(forKey: AmpedDefaults.autoOffSettingKey)
        return CommandReply(keepAwake: false, lidClosed: false, autoOff: autoOff ?? false)
    }

    if !isRunning { launchAmped() }
    guard let connection = connected ?? waitForAmped() else {
        fail("Could not reach Amped. If it was just updated, quit it and open it again.")
    }

    CommandSocket.setReadTimeout(seconds: 30, on: connection)
    try? connection.write(contentsOf: Data(command.rawValue.utf8))
    shutdown(connection.fileDescriptor, SHUT_WR)
    guard let data = try? connection.readToEnd(), let reply = try? JSONDecoder().decode(CommandReply.self, from: data) else {
        fail("Amped did not answer. Check whether it is showing a dialog.")
    }
    return reply
}

let arguments = CommandLine.arguments.dropFirst()
if arguments.contains("--help") {
    print(usage)
    exit(0)
}
guard let command = Command(rawValue: arguments.filter { $0 != "--json" }.joined(separator: " ")) else {
    fail(usage, code: 64)
}

let reply = send(command)
if let error = reply.error { fail(error) }

if arguments.contains("--json") {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    print(String(decoding: try encoder.encode(reply), as: UTF8.self))
} else {
    print("Keep Awake: \(reply.keepAwake ? "on" : "off")")
    print("Keep Running While Locked: \(reply.lidClosed ? "on" : "off")")
    print("Auto-off at 20% Battery: \(reply.autoOff ? "on" : "off")")
}
