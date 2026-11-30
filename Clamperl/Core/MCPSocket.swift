import Darwin
import Foundation

// the app serves mcp on a unix socket; `Clamperl --mcp` is a stdio <-> socket pipe agents launch
enum MCPSocket {
    static var path: String {
        ConfigStore.defaultDirectory.appendingPathComponent("mcp.sock").path
    }

    static func connect(to path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let ok = withAddress(path) { addr, len in Darwin.connect(fd, addr, len) == 0 } ?? false
        guard ok else {
            close(fd)
            return nil
        }
        noSigPipe(fd)
        return fd
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
    }
}

final class MCPSocketServer: Sendable {
    private let path: String
    private let fd: Int32
    private let handler: MCPServer

    // nil if another instance already serves the socket or binding fails
    init?(handler: MCPServer, path: String = MCPSocket.path) {
        if let existing = MCPSocket.connect(to: path) {
            close(existing)
            ClamperlLog.mcp.notice("socket already served by another instance")
            return nil
        }
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            ClamperlLog.mcp.error("socket() failed: \(errno, privacy: .public)")
            return nil
        }
        let bound = MCPSocket.withAddress(path) { addr, len in bind(fd, addr, len) == 0 } ?? false
        guard bound, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            ClamperlLog.mcp.error("socket bind/listen failed: \(errno, privacy: .public)")
            close(fd)
            return nil
        }

        self.path = path
        self.fd = fd
        self.handler = handler
        ClamperlLog.mcp.info("serving \(path, privacy: .public)")
        Thread.detachNewThread { [self] in acceptLoop() }
    }

    func stop() {
        unlink(path)
    }

    private func acceptLoop() {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                ClamperlLog.mcp.error("accept failed: \(errno, privacy: .public)")
                return
            }
            ClamperlLog.mcp.debug("mcp client connected")
            MCPSocket.noSigPipe(client)
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    deinit {
        close(fd)
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(client, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return }
            buffer.append(contentsOf: chunk[0..<n])

            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[buffer.startIndex..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) else { continue }

                let handler = handler
                let reply = DispatchQueue.main.sync {
                    MainActor.assumeIsolated { handler.handle(line) }
                }
                guard let reply else { continue }
                guard MCPSocket.writeAll(client, reply + Data([0x0A])) else { return }
            }
        }
    }
}

// `Clamperl --mcp`: pipes stdio to the running app, launching it first if needed
enum MCPBridge {
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        guard let sock = connectOrLaunch() else {
            FileHandle.standardError.write(Data("clamperl: couldn't reach Clamperl.app at \(MCPSocket.path)\n".utf8))
            exit(1)
        }

        Thread.detachNewThread {
            pump(from: STDIN_FILENO, to: sock)
            exit(0)
        }
        pump(from: sock, to: STDOUT_FILENO)
        exit(0)
    }

    private static func connectOrLaunch() -> Int32? {
        if let fd = MCPSocket.connect(to: MCPSocket.path) { return fd }

        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", Bundle.main.bundleURL.path]
        try? open.run()
        open.waitUntilExit()

        for _ in 0..<75 {
            usleep(200_000)
            if let fd = MCPSocket.connect(to: MCPSocket.path) { return fd }
        }
        return nil
    }

    private static func pump(from input: Int32, to output: Int32) {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(input, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { return }
            guard MCPSocket.writeAll(output, Data(chunk[0..<n])) else { return }
        }
    }
}
