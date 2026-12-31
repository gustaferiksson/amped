import Foundation

enum Command: String {
    case status
    case on
    case off
    case awakeOn = "awake on"
    case awakeOff = "awake off"
    case lidOn = "lid on"
    case lidOff = "lid off"
}

struct CommandReply: Codable {
    let keepAwake: Bool
    let lidClosed: Bool
    let autoOff: Bool
    var error: String?
}

enum CommandSocket {
    static let url = URL.applicationSupportDirectory.appending(path: "Amped/command.sock")

    static func open(_ attach: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> FileHandle? {
        let path = Array(url.path(percentEncoded: false).utf8)
        var address = sockaddr_un()
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let status = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                attach(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return status == 0 ? handle : nil
    }

    static func setReadTimeout(seconds: Int, on handle: FileHandle) {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(handle.fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }
}
