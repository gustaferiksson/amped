import Foundation

@MainActor
enum CommandServer {
    private static var source: DispatchSourceRead?

    static func start() {
        try? FileManager.default.createDirectory(at: CommandSocket.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: CommandSocket.url)
        guard let listener = CommandSocket.open(bind), listen(listener.fileDescriptor, 8) == 0 else { return }

        let source = DispatchSource.makeReadSource(fileDescriptor: listener.fileDescriptor, queue: .global())
        source.setEventHandler { acceptClient(of: listener) }
        source.resume()
        self.source = source
    }

    private nonisolated static func acceptClient(of listener: FileHandle) {
        let descriptor = accept(listener.fileDescriptor, nil, nil)
        guard descriptor >= 0 else { return }
        let client = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        CommandSocket.setReadTimeout(seconds: 1, on: client)
        // Without this, a client that quits before the reply kills Amped with SIGPIPE.
        var noSignal: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))

        guard let request = try? client.readToEnd(),
              let command = Command(rawValue: String(decoding: request, as: UTF8.self)) else { return }
        Task {
            guard let reply = try? JSONEncoder().encode(await run(command)) else { return }
            try? client.write(contentsOf: reply)
        }
    }

    private static func run(_ command: Command) async -> CommandReply {
        let controller = SleepController.shared
        var succeeded = true
        switch command {
        case .status: break
        case .on: succeeded = await controller.setActive(true)
        case .off: succeeded = await controller.setActive(false)
        case .awakeOn: controller.setKeepAwake(true)
        case .awakeOff: controller.setKeepAwake(false)
        case .lidOn: succeeded = await controller.setLidClosed(true)
        case .lidOff: succeeded = await controller.setLidClosed(false)
        }

        let failure = controller.awaitingApproval
            ? "Turn on Amped in System Settings under Background App Activity on this Mac, then try again."
            : "Amped could not change Keep Running While Locked."
        return CommandReply(
            keepAwake: controller.keepAwake,
            lidClosed: controller.lidClosed,
            autoOff: controller.autoOff,
            error: succeeded ? nil : failure
        )
    }
}
