import Foundation
import Darwin

struct RequestError: Error, CustomStringConvertible {
    let description: String
}

final class HTTPServer {
    private let socketPath: String
    private let core: LinkCore

    init(socketPath: String, core: LinkCore) {
        self.socketPath = socketPath
        self.core = core
    }

    func run() throws {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw RequestError(description: "socket() failed: \(errno)") }
        defer { Darwin.close(descriptor) }
        try bind(descriptor)
        defer { removeOwnedSocket() }
        guard Darwin.listen(descriptor, 64) == 0 else { throw RequestError(description: "listen() failed: \(errno)") }
        print("Agent Link native core listening on \(socketPath)")
        while true {
            let client = Darwin.accept(descriptor, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                throw RequestError(description: "accept() failed: \(errno)")
            }
            var noSignal: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            do { try serveOne(client) }
            catch { writeResponse(client, .init(status: 400, body: ["error": String(describing: error)])) }
            Darwin.close(client)
        }
    }

    private func bind(_ descriptor: Int32) throws {
        var existingMetadata = stat()
        if lstat(socketPath, &existingMetadata) == 0 {
            let probe = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard probe >= 0 else { throw RequestError(description: "cannot probe existing socket: \(errno)") }
            defer { Darwin.close(probe) }
            var address = try socketAddress(socketPath)
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if result == 0 { throw RequestError(description: "Agent Link core already listens at \(socketPath)") }
            guard errno == ECONNREFUSED else { throw RequestError(description: "cannot safely replace existing socket (errno \(errno))") }
            var metadata = stat()
            guard lstat(socketPath, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFSOCK else {
                throw RequestError(description: "refusing to remove a non-socket at \(socketPath)")
            }
            guard unlink(socketPath) == 0 else { throw RequestError(description: "cannot remove stale socket (errno \(errno))") }
        }
        var address = try socketAddress(socketPath)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw RequestError(description: "bind() failed: \(errno)") }
        guard chmod(socketPath, 0o600) == 0 else { throw RequestError(description: "chmod() failed: \(errno)") }
        var metadata = stat()
        guard lstat(socketPath, &metadata) == 0 else { throw RequestError(description: "could not stat owned socket") }
        ownedDevice = metadata.st_dev
        ownedInode = metadata.st_ino
    }

    private var ownedDevice: dev_t?
    private var ownedInode: ino_t?

    private func removeOwnedSocket() {
        guard let ownedDevice, let ownedInode else { return }
        var metadata = stat()
        guard lstat(socketPath, &metadata) == 0, metadata.st_dev == ownedDevice, metadata.st_ino == ownedInode else { return }
        _ = unlink(socketPath)
    }

    private func socketAddress(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < capacity else { throw RequestError(description: "Unix socket path is too long") }
        withUnsafeMutablePointer(to: &address.sun_path) { pathPointer in
            let destination = UnsafeMutableRawPointer(pathPointer).assumingMemoryBound(to: CChar.self)
            _ = path.withCString { strlcpy(destination, $0, capacity) }
        }
        return address
    }

    private func serveOne(_ descriptor: Int32) throws {
        let request = try readRequest(descriptor)
        let response = core.handle(method: request.method, target: request.target, body: request.body)
        writeResponse(descriptor, response)
    }

    private func readRequest(_ descriptor: Int32) throws -> (method: String, target: String, body: [String: Any]) {
        let headerBoundary = Data([13, 10, 13, 10])
        var bytes = Data()
        var headerRange: Range<Data.Index>?
        while headerRange == nil {
            guard bytes.count <= 16_384 else { throw RequestError(description: "request headers too large") }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.recv(descriptor, &chunk, chunk.count, 0)
            guard count > 0 else { throw RequestError(description: "connection closed before headers") }
            bytes.append(contentsOf: chunk.prefix(count))
            headerRange = bytes.range(of: headerBoundary)
        }
        guard let headerRange else { throw RequestError(description: "invalid HTTP headers") }
        let headerText = String(decoding: bytes[..<headerRange.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let first = lines.first else { throw RequestError(description: "missing HTTP request line") }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { throw RequestError(description: "invalid HTTP request line") }
        let contentLength = lines.dropFirst().compactMap { line -> Int? in
            guard let colon = line.firstIndex(of: ":"), line[..<colon].lowercased() == "content-length" else { return nil }
            return Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }.first ?? 0
        guard contentLength >= 0 && contentLength <= 64_000 else { throw RequestError(description: "request body too large") }
        let bodyStart = headerRange.upperBound
        while bytes.count - bodyStart < contentLength {
            var chunk = [UInt8](repeating: 0, count: min(4096, contentLength - (bytes.count - bodyStart)))
            let count = Darwin.recv(descriptor, &chunk, chunk.count, 0)
            guard count > 0 else { throw RequestError(description: "connection closed during request body") }
            bytes.append(contentsOf: chunk.prefix(count))
        }
        var body: [String: Any] = [:]
        if contentLength > 0 {
            let data = bytes[bodyStart..<(bodyStart + contentLength)]
            guard let object = try JSONSerialization.jsonObject(with: Data(data)) as? [String: Any] else { throw RequestError(description: "request body must be a JSON object") }
            body = object
        }
        return (String(parts[0]), String(parts[1]), body)
    }

    private func writeResponse(_ descriptor: Int32, _ response: APIResponse) {
        let data = (try? JSONSerialization.data(withJSONObject: response.body, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
        let reasons = [200: "OK", 202: "Accepted", 201: "Created", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 409: "Conflict", 500: "Internal Server Error"]
        let header = "HTTP/1.1 \(response.status) \(reasons[response.status] ?? "Response")\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(data.count)\r\n\r\n"
        let headerData = Data(header.utf8)
        writeAll(descriptor, data: headerData)
        writeAll(descriptor, data: data)
    }

    private func writeAll(_ descriptor: Int32, data: Data) {
        data.withUnsafeBytes { pointer in
            guard let base = pointer.baseAddress else { return }
            var offset = 0
            while offset < pointer.count {
                let written = Darwin.write(descriptor, base.advanced(by: offset), pointer.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}
