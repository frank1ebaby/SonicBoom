// How the `boom` CLI talks to the running app: one JSON request line over a private Unix socket at
// ~/.sonic-boom/boom.sock (folder 0700, socket 0600, same-user peers only), one JSON reply line back.

import Foundation

struct BoomRequest: Codable, Equatable {
    enum Command: String, Codable { case speak, mute, unmute, stop, status }
    var cmd: Command
    var text: String?
    var engine: String?
    var voice: String?
    /// Which speaker this is, so it cuts off only its own older message, and its name for Recent
    /// when known (0.10.0, `Caller`). With `stop`, the only speaker to stop; without one, everyone.
    var speaker: String?
    var from: String?
}

struct BoomReply: Codable, Equatable {
    var ok: Bool
    var result: String?
    var muted: Bool?
    var engine: String?
    var voice: String?
    var error: String?
    /// Where each cloud engine's key comes from ("saved", "shell", "none"); never the key.
    var keys: [String: String]?
    /// How many are speaking right now (0.10.0), and who, oldest first (0.12.0).
    var speaking: Int?
    var speakers: [Speaker]?
    /// Whether Compact and Pin is on (set in the window only).
    var compact: Bool?
    /// Voice IDs saved in Settings ▸ Voices, per cloud engine (0.4.0).
    var savedVoices: [String: [String]]?
    /// Voice names per cloud engine, by ID: built-in and saved (0.9.0).
    var voiceNames: [String: [String: String]]?
    /// The ElevenLabs model chosen in Settings (0.9.0).
    var elevenLabsModel: String?
    /// A newer Sonic Boom release (0.5.1). Always set on a status reply while one is available; on
    /// other replies only once per version, so `boom` announces it once.
    var update: String?

    struct Speaker: Codable, Equatable {
        var name: String
        var session: String?
    }
}

enum BoomSocket {
    static let maxRequestBytes = 1 << 20

    static func path(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        SonicBoomHome(environment: environment).socketPath
    }

    /// Fills a sockaddr_un; nil if the path is too long for one.
    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return addr
    }

    /// Connects to the socket; returns the descriptor or nil.
    static func connect(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 { close(fd); return nil }
        return fd
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Reads up to the first newline (or EOF). Nil on error, timeout or oversize.
    static func readLine(_ fd: Int32) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { return nil }
            if n == 0 { return data }
            data.append(contentsOf: buffer[0..<n])
            if let newline = data.firstIndex(of: 0x0A) { return data[data.startIndex..<newline] }
            if data.count > maxRequestBytes { return nil }
        }
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }

    static func encodeLine<T: Encodable>(_ value: T) -> Data {
        var data = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }
}

/// Accepts CLI requests and hands each to `handler` on the main actor.
final class BoomServer: @unchecked Sendable {
    typealias Handler = @MainActor (BoomRequest) async -> BoomReply

    /// At most this many `boom` requests are handled at once; more are told to try again, so a
    /// runaway script can't tie up the app (security checklist 3.4).
    static let maxConnections = 10
    static let busyMessage = "Sonic Boom is busy (too many boom commands at once); try again in a moment"

    let path: String
    private let handler: Handler
    private let slots: Slots
    private var listener: Int32 = -1

    init(path: String = BoomSocket.path(), maxConnections: Int = BoomServer.maxConnections,
         handler: @escaping Handler) {
        self.path = path
        self.handler = handler
        self.slots = Slots(limit: maxConnections)
    }

    enum StartError: Error, CustomStringConvertible {
        case alreadyRunning, failed(String)
        var description: String {
            switch self {
            case .alreadyRunning: return "another Sonic Boom is already listening"
            case .failed(let what): return what
            }
        }
    }

    func start() throws {
        SonicBoomHome.ensurePrivateFolder(URL(fileURLWithPath: (path as NSString).deletingLastPathComponent))
        if let live = BoomSocket.connect(path) {
            close(live)
            throw StartError.alreadyRunning
        }
        unlink(path) // stale socket from a previous run
        guard var addr = BoomSocket.address(path) else { throw StartError.failed("socket path too long") }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.failed("socket()") }
        let previous = umask(0o077)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previous)
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw StartError.failed("bind/listen errno \(errno)")
        }
        chmod(path, 0o600)
        listener = fd
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    func stop() {
        guard listener >= 0 else { return }
        close(listener)
        listener = -1
        unlink(path)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                switch errno {
                case EINTR, ECONNABORTED:
                    continue
                case EMFILE, ENFILE, ENOBUFS, ENOMEM:
                    usleep(100_000) // out of file descriptors or memory: wait, never stop listening
                    continue
                default:
                    return // listener closed
                }
            }
            guard slots.take() else {
                refuseBusy(client)
                continue
            }
            DispatchQueue.global().async { [self] in
                defer { slots.give() }
                serve(client)
            }
        }
    }

    /// Answers a request over the limit with a short "busy" reply, on the accept thread (at most
    /// about a second), so a flood is handled one at a time instead of piling up threads.
    private func refuseBusy(_ fd: Int32) {
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        BoomSocket.setTimeout(fd, seconds: 1)
        guard let line = BoomSocket.readLine(fd), !line.isEmpty else { return } // probe or hang-up
        _ = BoomSocket.writeAll(fd, BoomSocket.encodeLine(BoomReply(ok: false, error: Self.busyMessage)))
    }

    /// Counts the requests being handled.
    private final class Slots: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var used = 0
        init(limit: Int) { self.limit = limit }
        func take() -> Bool {
            lock.withLock {
                guard used < limit else { return false }
                used += 1
                return true
            }
        }
        func give() { lock.withLock { used -= 1 } }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return }
        BoomSocket.setTimeout(fd, seconds: 5)
        let reply: BoomReply
        guard let line = BoomSocket.readLine(fd), !line.isEmpty else { return } // probe or hang-up
        if let request = try? JSONDecoder().decode(BoomRequest.self, from: line) {
            let done = DispatchSemaphore(value: 0)
            let box = ReplyBox()
            let handler = self.handler
            Task { @MainActor in
                box.reply = await handler(request)
                done.signal()
            }
            done.wait()
            reply = box.reply ?? BoomReply(ok: false, error: "no reply")
        } else {
            reply = BoomReply(ok: false, error: "bad request")
        }
        BoomSocket.setTimeout(fd, seconds: 5)
        _ = BoomSocket.writeAll(fd, BoomSocket.encodeLine(reply))
    }

    private final class ReplyBox: @unchecked Sendable { var reply: BoomReply? }
}

enum BoomClient {
    enum Failure: Error, CustomStringConvertible {
        case notRunning, noReply
        var description: String {
            switch self {
            case .notRunning: return "couldn't reach Sonic Boom (is the app installed?)"
            case .noReply: return "Sonic Boom didn't answer"
            }
        }
    }

    /// Sends one request. If the app isn't running and `launch` is given, calls it once and waits
    /// up to `wait` seconds for the socket to appear.
    static func send(_ request: BoomRequest, path: String = BoomSocket.path(),
                     launch: (() -> Void)? = nil, wait: TimeInterval = 10) throws -> BoomReply {
        var fd = BoomSocket.connect(path)
        if fd == nil, let launch {
            launch()
            let deadline = Date().addingTimeInterval(wait)
            while fd == nil, Date() < deadline {
                usleep(100_000)
                fd = BoomSocket.connect(path)
            }
        }
        guard let fd else { throw Failure.notRunning }
        defer { close(fd) }
        // The app may still be loading ~/.zshrc (up to 10 s) before it can answer.
        BoomSocket.setTimeout(fd, seconds: 20)
        guard BoomSocket.writeAll(fd, BoomSocket.encodeLine(request)),
              let line = BoomSocket.readLine(fd),
              let reply = try? JSONDecoder().decode(BoomReply.self, from: line) else {
            throw Failure.noReply
        }
        return reply
    }
}
