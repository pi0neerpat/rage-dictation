import Foundation
import Darwin

public enum VMBridge {
    public static let defaultHost = "192.168.64.1"
    public static let defaultPort: UInt16 = 8783
    public static let maxLineBytes = 65_536

    private struct Frame: Codable {
        let text: String
    }

    static func encode(_ text: String) -> Data? {
        guard var data = try? JSONEncoder().encode(Frame(text: text)) else { return nil }
        data.append(0x0A)
        return data.count <= maxLineBytes + 1 ? data : nil
    }

    static func decode(_ line: Data) -> String? {
        guard line.count <= maxLineBytes,
              let frame = try? JSONDecoder().decode(Frame.self, from: line) else { return nil }
        return frame.text
    }

    static func makeAddress(host: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1,
              addr.sin_addr.s_addr != INADDR_ANY else { return nil }
        return addr
    }

    static func configureClientSocket(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
    }
}

public final class VMBridgeServer {
    private let host: String
    private let port: UInt16
    private let retryInterval: TimeInterval
    private let onConnectionChange: ((Bool) -> Void)?
    private let queue = DispatchQueue(label: "rage-dictation.vm-bridge-server")

    private var running = false
    private var _boundPort: UInt16 = 0
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var retryTimer: DispatchSourceTimer?
    private var clientFD: Int32 = -1
    private var clientReadSource: DispatchSourceRead?

    public var boundPort: UInt16 { queue.sync { _boundPort } }
    public var isConnected: Bool { queue.sync { clientFD >= 0 } }

    public init(host: String = VMBridge.defaultHost, port: UInt16 = VMBridge.defaultPort,
                retryInterval: TimeInterval = 5.0, onConnectionChange: ((Bool) -> Void)? = nil) {
        self.host = host
        self.port = port
        self.retryInterval = retryInterval
        self.onConnectionChange = onConnectionChange
    }

    deinit { stop() }

    public func start() {
        queue.sync {
            guard !running else { return }
            running = true
            tryBindLocked()
        }
    }

    public func stop() {
        queue.sync {
            running = false
            retryTimer?.cancel()
            retryTimer = nil
            closeClientLocked(notify: false)
            if let acceptSource {
                acceptSource.cancel()
                self.acceptSource = nil
            } else if listenFD >= 0 {
                Darwin.close(listenFD)
            }
            listenFD = -1
            _boundPort = 0
        }
    }

    @discardableResult
    public func send(_ text: String) -> Bool {
        guard !text.isEmpty, let payload = VMBridge.encode(text) else { return false }
        return queue.sync { sendDataLocked(payload) }
    }

    @discardableResult
    func sendRaw(_ data: Data) -> Bool {
        queue.sync { sendDataLocked(data) }
    }

    private func tryBindLocked() {
        guard running, listenFD < 0, var addr = VMBridge.makeAddress(host: host, port: port) else { return }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { scheduleRetryLocked(); return }

        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let err = errno
            Darwin.close(fd)
            if err == EADDRNOTAVAIL || err == ENETDOWN || err == EADDRINUSE { scheduleRetryLocked() }
            return
        }
        guard Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            scheduleRetryLocked()
            return
        }

        var actual = sockaddr_in()
        var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &actualLen)
            }
        }
        _boundPort = ok == 0 ? UInt16(bigEndian: actual.sin_port) : port
        listenFD = fd
        retryTimer?.cancel()
        retryTimer = nil

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.listenFD == fd else { return }
            while true {
                let cfd = Darwin.accept(fd, nil, nil)
                if cfd < 0 { break }
                self.installClientLocked(cfd)
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        acceptSource = source
        source.resume()
    }

    private func scheduleRetryLocked() {
        guard running, retryTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + retryInterval, repeating: retryInterval)
        timer.setEventHandler { [weak self] in self?.tryBindLocked() }
        retryTimer = timer
        timer.resume()
    }

    private func installClientLocked(_ fd: Int32) {
        let wasConnected = clientFD >= 0
        closeClientLocked(notify: false)
        VMBridge.configureClientSocket(fd)
        clientFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self, self.clientFD == fd else { return }
            var discard = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &discard, discard.count)
                if n > 0 { continue }
                if n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                    self.closeClientLocked(notify: true)
                }
                break
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        clientReadSource = source
        source.resume()
        if !wasConnected { notifyConnectionChange(true) }
    }

    private func closeClientLocked(notify: Bool) {
        let hadClient = clientFD >= 0
        if let source = clientReadSource {
            source.cancel()
            clientReadSource = nil
        } else if clientFD >= 0 {
            Darwin.close(clientFD)
        }
        clientFD = -1
        if notify && hadClient { notifyConnectionChange(false) }
    }

    private func notifyConnectionChange(_ connected: Bool) {
        guard let onConnectionChange else { return }
        DispatchQueue.main.async { onConnectionChange(connected) }
    }

    private func sendDataLocked(_ data: Data) -> Bool {
        guard clientFD >= 0 else { return false }
        let fd = clientFD
        var sent = 0
        let total = data.count
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            while sent < total {
                let n = Darwin.send(fd, base.advanced(by: sent), total - sent, 0)
                if n > 0 {
                    sent += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if Darwin.poll(&pfd, 1, 200) > 0 && (pfd.revents & Int16(POLLOUT)) != 0 { continue }
                }
                closeClientLocked(notify: true)
                return false
            }
            return true
        }
    }
}

public final class VMBridgeClient {
    private let host: String
    private let port: UInt16
    private let reconnectInterval: TimeInterval
    private let onText: (String) -> Void
    private let queue = DispatchQueue(label: "rage-dictation.vm-bridge-client")
    private let stateLock = NSLock()
    private var started = false
    private var stopped = false
    private var wakePipe: [Int32] = [-1, -1]

    public init(host: String = VMBridge.defaultHost, port: UInt16 = VMBridge.defaultPort,
                reconnectInterval: TimeInterval = 2.0, onText: @escaping (String) -> Void) {
        self.host = host
        self.port = port
        self.reconnectInterval = reconnectInterval
        self.onText = onText
    }

    deinit { stop() }

    public func start() {
        stateLock.lock()
        guard !started else { stateLock.unlock(); return }
        started = true
        stopped = false
        var fds: [Int32] = [-1, -1]
        if Darwin.pipe(&fds) == 0 {
            for fd in fds {
                let flags = fcntl(fd, F_GETFL, 0)
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            }
            wakePipe = fds
        }
        stateLock.unlock()
        queue.async { [weak self] in self?.runLoop() }
    }

    public func stop() {
        stateLock.lock()
        let wasStarted = started
        stopped = true
        let writeFD = wakePipe[1]
        stateLock.unlock()

        if writeFD >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(writeFD, &byte, 1)
        }
        if wasStarted { queue.sync {} }

        stateLock.lock()
        if wakePipe[0] >= 0 { Darwin.close(wakePipe[0]); wakePipe[0] = -1 }
        if wakePipe[1] >= 0 { Darwin.close(wakePipe[1]); wakePipe[1] = -1 }
        started = false
        stateLock.unlock()
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }

    private var wakeReadFD: Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return wakePipe[0]
    }

    private func runLoop() {
        while !isStopped {
            if let fd = connectWithTimeout(timeoutMs: 2_000) {
                readSession(fd)
                Darwin.close(fd)
            }
            if !isStopped { waitInterruptible(reconnectInterval) }
        }
    }

    private func connectWithTimeout(timeoutMs: Int32) -> Int32? {
        guard var addr = VMBridge.makeAddress(host: host, port: port) else { return nil }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        VMBridge.configureClientSocket(fd)

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return fd }
        guard errno == EINPROGRESS else { Darwin.close(fd); return nil }

        var pfds = [
            pollfd(fd: fd, events: Int16(POLLOUT), revents: 0),
            pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
        ]
        let count: nfds_t = wakeReadFD >= 0 ? 2 : 1
        let ready = Darwin.poll(&pfds, count, timeoutMs)
        guard ready > 0, !isStopped, (pfds[0].revents & Int16(POLLOUT)) != 0 else {
            Darwin.close(fd)
            return nil
        }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private func readSession(_ fd: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while !isStopped {
            var pfds = [
                pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0)
            ]
            let count: nfds_t = wakeReadFD >= 0 ? 2 : 1
            let ready = Darwin.poll(&pfds, count, -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return
            }
            if isStopped || (count == 2 && (pfds[1].revents & Int16(POLLIN)) != 0) { return }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
                return
            }
            if n == 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            while let newline = buffer.firstIndex(of: 0x0A) {
                if newline > VMBridge.maxLineBytes { return }
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                if let text = VMBridge.decode(line), !text.isEmpty { onText(text) }
            }
            if buffer.count > VMBridge.maxLineBytes { return }
        }
    }

    private func waitInterruptible(_ seconds: TimeInterval) {
        let ms = max(1, Int32((seconds * 1_000).rounded()))
        let wfd = wakeReadFD
        guard wfd >= 0 else { Thread.sleep(forTimeInterval: seconds); return }
        var pfd = pollfd(fd: wfd, events: Int16(POLLIN), revents: 0)
        _ = Darwin.poll(&pfd, 1, ms)
    }
}
