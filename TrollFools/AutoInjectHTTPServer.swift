//
//  AutoInjectHTTPServer.swift
//  TrollFools
//
//  Created by AutoInject on 2026/12/12.
//

import Darwin
import Foundation
import Network

struct AutoInjectHTTPRequest {
    let method: String
    let path: String
    let queryItems: [String: String]
    let headers: [String: String]
    let body: Data

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }
}

struct AutoInjectHTTPResponse {
    let statusCode: Int
    let reasonPhrase: String
    let contentType: String
    let body: Data

    static func json<T: Encodable>(_ value: T, statusCode: Int = 200) -> AutoInjectHTTPResponse {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return AutoInjectHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: Self.reason(for: statusCode),
            contentType: "application/json; charset=utf-8",
            body: data
        )
    }

    static func jsonDict(_ dict: [String: Any], statusCode: Int = 200) -> AutoInjectHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return AutoInjectHTTPResponse(
            statusCode: statusCode,
            reasonPhrase: Self.reason(for: statusCode),
            contentType: "application/json; charset=utf-8",
            body: data
        )
    }

    static func error(_ message: String, statusCode: Int = 400) -> AutoInjectHTTPResponse {
        jsonDict(["ok": false, "error": message], statusCode: statusCode)
    }

    func serialized() -> Data {
        var headerText = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\n"
        headerText += "Content-Type: \(contentType)\r\n"
        headerText += "Content-Length: \(body.count)\r\n"
        headerText += "Access-Control-Allow-Origin: *\r\n"
        headerText += "Connection: close\r\n\r\n"
        var payload = Data(headerText.utf8)
        payload.append(body)
        return payload
    }

    private static func reason(for code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 202: return "Accepted"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 413: return "Payload Too Large"
        case 500: return "Internal Server Error"
        default: return "OK"
        }
    }
}

struct AutoInjectMultipartPart {
    let fieldName: String
    let fileName: String?
    let contentType: String?
    let data: Data
}

enum AutoInjectHTTPParser {
    static func parseMultipart(body: Data, contentType: String) -> [AutoInjectMultipartPart]? {
        guard let boundary = extractBoundary(from: contentType) else {
            return nil
        }

        let delimiter = Data("--\(boundary)".utf8)
        let headerSeparator = Data("\r\n\r\n".utf8)
        let crlf = Data("\r\n".utf8)
        let closingMarker = Data("--".utf8)

        var parts = [AutoInjectMultipartPart]()
        var searchIndex = body.startIndex

        guard let firstBoundary = body.range(of: delimiter, in: searchIndex ..< body.endIndex) else {
            return nil
        }
        searchIndex = firstBoundary.upperBound

        while searchIndex < body.endIndex {
            // Check for closing "--"
            if body.distance(from: searchIndex, to: body.endIndex) >= 2,
               body[searchIndex ..< body.index(searchIndex, offsetBy: 2)] == closingMarker
            {
                break
            }

            // Skip optional CRLF right after boundary
            if body.distance(from: searchIndex, to: body.endIndex) >= 2,
               body[searchIndex ..< body.index(searchIndex, offsetBy: 2)] == crlf
            {
                searchIndex = body.index(searchIndex, offsetBy: 2)
            }

            guard let headerEnd = body.range(of: headerSeparator, in: searchIndex ..< body.endIndex) else {
                break
            }

            let rawHeadersData = body[searchIndex ..< headerEnd.lowerBound]
            let partBodyStart = headerEnd.upperBound

            guard let nextBoundary = body.range(of: delimiter, in: partBodyStart ..< body.endIndex) else {
                break
            }

            var partBodyEnd = nextBoundary.lowerBound
            if partBodyEnd >= body.index(partBodyStart, offsetBy: 2, limitedBy: partBodyEnd) ?? partBodyEnd {
                let prevTwo = body.index(partBodyEnd, offsetBy: -2)
                if prevTwo >= partBodyStart, body[prevTwo ..< partBodyEnd] == crlf {
                    partBodyEnd = prevTwo
                }
            }

            let partData = Data(body[partBodyStart ..< partBodyEnd])
            if let headersString = String(data: rawHeadersData, encoding: .utf8) {
                var headerMap = [String: String]()
                for line in headersString.components(separatedBy: "\r\n") {
                    if let colon = line.firstIndex(of: ":") {
                        let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                        let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                        headerMap[key] = value
                    }
                }

                if let disposition = headerMap["content-disposition"] {
                    let fieldName = extractDispositionParam("name", from: disposition) ?? ""
                    let fileName = extractDispositionParam("filename", from: disposition)
                    parts.append(AutoInjectMultipartPart(
                        fieldName: fieldName,
                        fileName: fileName,
                        contentType: headerMap["content-type"],
                        data: partData
                    ))
                }
            }

            searchIndex = nextBoundary.upperBound
        }

        return parts
    }

    static func decodeChunked(_ raw: Data, maxBytes: Int = 256 * 1024 * 1024) -> Data? {
        var decoder = IncrementalChunkedDecoder(maxBytes: maxBytes)
        switch decoder.consume(raw) {
        case let .complete(data):
            return data
        case .needMoreData, .error:
            return nil
        }
    }

    struct IncrementalChunkedDecoder {
        enum Result {
            case needMoreData
            case complete(Data)
            case error(statusCode: Int, message: String)
        }

        private enum Phase {
            case readingSizeLine
            case readingChunkData(remaining: Int)
            case readingChunkCRLF
            case readingTrailers
            case done
            case failed(Int, String)
        }

        private static let crlf = Data("\r\n".utf8)
        private static let maxSizeLineLength = 8192

        let maxBytes: Int
        private var phase: Phase = .readingSizeLine
        private var pending = Data()
        private var output = Data()

        init(maxBytes: Int = 256 * 1024 * 1024) {
            self.maxBytes = max(0, maxBytes)
        }

        mutating func consume(_ chunk: Data) -> Result {
            if !chunk.isEmpty {
                pending.append(chunk)
            }

            while true {
                switch phase {
                case .done:
                    return .complete(output)
                case let .failed(code, msg):
                    return .error(statusCode: code, message: msg)

                case .readingSizeLine:
                    guard let lineEnd = pending.range(of: Self.crlf) else {
                        if pending.count > Self.maxSizeLineLength {
                            phase = .failed(400, "Invalid chunk header")
                            return .error(statusCode: 400, message: "Invalid chunk header")
                        }
                        return .needMoreData
                    }
                    guard let sizeLine = String(data: pending[pending.startIndex ..< lineEnd.lowerBound], encoding: .ascii) else {
                        phase = .failed(400, "Invalid chunk header")
                        return .error(statusCode: 400, message: "Invalid chunk header")
                    }
                    let sizeHex = sizeLine.split(separator: ";", maxSplits: 1).first?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !sizeHex.isEmpty,
                          sizeHex.allSatisfy(\.isHexDigit),
                          let chunkSize = Int(sizeHex, radix: 16),
                          chunkSize >= 0
                    else {
                        phase = .failed(400, "Invalid chunk size")
                        return .error(statusCode: 400, message: "Invalid chunk size")
                    }
                    guard chunkSize <= maxBytes, chunkSize <= maxBytes - output.count else {
                        phase = .failed(413, "Payload too large")
                        return .error(statusCode: 413, message: "Payload too large")
                    }
                    pending.removeSubrange(pending.startIndex ..< lineEnd.upperBound)
                    if chunkSize == 0 {
                        phase = .readingTrailers
                    } else {
                        phase = .readingChunkData(remaining: chunkSize)
                    }

                case let .readingChunkData(remaining):
                    guard !pending.isEmpty else {
                        return .needMoreData
                    }
                    let take = min(remaining, pending.count)
                    let endIdx = pending.index(pending.startIndex, offsetBy: take)
                    output.append(pending[pending.startIndex ..< endIdx])
                    pending.removeSubrange(pending.startIndex ..< endIdx)
                    let left = remaining - take
                    if left == 0 {
                        phase = .readingChunkCRLF
                    } else {
                        phase = .readingChunkData(remaining: left)
                        return .needMoreData
                    }

                case .readingChunkCRLF:
                    guard pending.count >= 2 else {
                        return .needMoreData
                    }
                    let endIdx = pending.index(pending.startIndex, offsetBy: 2)
                    guard pending[pending.startIndex ..< endIdx] == Self.crlf else {
                        phase = .failed(400, "Malformed chunk framing")
                        return .error(statusCode: 400, message: "Malformed chunk framing")
                    }
                    pending.removeSubrange(pending.startIndex ..< endIdx)
                    phase = .readingSizeLine

                case .readingTrailers:
                    if pending.count >= 2,
                       pending[pending.startIndex ..< pending.index(pending.startIndex, offsetBy: 2)] == Self.crlf
                    {
                        pending.removeSubrange(pending.startIndex ..< pending.index(pending.startIndex, offsetBy: 2))
                        phase = .done
                        return .complete(output)
                    }
                    let trailerEndMarker = Data("\r\n\r\n".utf8)
                    if let trailerEnd = pending.range(of: trailerEndMarker) {
                        pending.removeSubrange(pending.startIndex ..< trailerEnd.upperBound)
                        phase = .done
                        return .complete(output)
                    }
                    if pending.count > 65536 {
                        phase = .failed(400, "Chunk trailers too large")
                        return .error(statusCode: 400, message: "Chunk trailers too large")
                    }
                    return .needMoreData
                }
            }
        }
    }

    private static func extractBoundary(from contentType: String) -> String? {
        for component in contentType.split(separator: ";") {
            let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("boundary=") {
                var value = String(trimmed.dropFirst("boundary=".count))
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func extractDispositionParam(_ param: String, from disposition: String) -> String? {
        let lowerPrefix = "\(param.lowercased())="
        for component in disposition.split(separator: ";") {
            let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix(lowerPrefix) {
                var value = String(trimmed.dropFirst(lowerPrefix.count))
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                return value
            }
        }
        return nil
    }
}

enum AutoInjectNetworkHelper {
    struct InterfaceAddress: Identifiable, Equatable {
        var id: String { "\(interface)-\(address)" }
        let interface: String
        let address: String
    }

    static func localIPv4Addresses() -> [InterfaceAddress] {
        var result = [InterfaceAddress]()
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isRunning = (flags & IFF_RUNNING) == IFF_RUNNING
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK

            if isUp, isRunning, !isLoopback, let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254.") {
                        result.append(InterfaceAddress(interface: name, address: ip))
                    }
                }
            }
            ptr = interface.ifa_next
        }

        // Prioritize Wi-Fi (en0), then other en*, then bridge/utun/other
        return result.sorted { lhs, rhs in
            let lRank = interfacePriority(lhs.interface)
            let rRank = interfacePriority(rhs.interface)
            if lRank != rRank {
                return lRank < rRank
            }
            return lhs.interface < rhs.interface
        }
    }

    static func primaryIPv4Address() -> String? {
        localIPv4Addresses().first?.address
    }

    private static func interfacePriority(_ name: String) -> Int {
        if name == "en0" { return 0 }
        if name.hasPrefix("en") { return 1 }
        if name.hasPrefix("bridge") { return 2 }
        if name.hasPrefix("pdp_ip") { return 3 }
        return 4
    }
}

final class AutoInjectHTTPServer {
    enum State: Equatable {
        case stopped
        case starting
        case listening(UInt16)
        case failed(String)
    }

    private static let maxBodyBytes = 256 * 1024 * 1024 // 256 MB
    private static let connectionIdleTimeoutSeconds: TimeInterval = 30.0
    private static let headerSeparator = Data("\r\n\r\n".utf8)

    private let queue = DispatchQueue(label: "wiki.qaq.TrollFools.autoInject.httpServer", qos: .userInitiated)
    private var listener: NWListener?
    private var activePort: UInt16 = 0
    private var activeConnections = [ObjectIdentifier: ConnectionContext]()

    var onStateChange: ((State) -> Void)?
    var requestHandler: ((AutoInjectHTTPRequest, @escaping (AutoInjectHTTPResponse) -> Void) -> Void)?

    deinit {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        for ctx in activeConnections.values {
            ctx.idleTimer?.cancel()
            ctx.idleTimer = nil
            ctx.finished = true
            ctx.connection.cancel()
        }
        activeConnections.removeAll()
    }

    func start(port: UInt16) {
        queue.async { [weak self] in
            self?.startOnQueue(port: port)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func startOnQueue(port: UInt16) {
        if let existing = listener, activePort == port {
            switch existing.state {
            case .ready, .setup:
                return
            default:
                break
            }
        }

        stopOnQueue(notify: false)

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            notifyState(.failed(NSLocalizedString("Invalid port number.", comment: "")))
            return
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true

        do {
            let newListener = try NWListener(using: parameters, on: nwPort)
            activePort = port
            listener = newListener
            notifyState(.starting)

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self, self.listener === newListener else { return }
                switch state {
                case .ready:
                    self.notifyState(.listening(port))
                case let .waiting(error):
                    self.teardownListener()
                    self.notifyState(.failed(error.localizedDescription))
                case let .failed(error):
                    self.teardownListener()
                    self.notifyState(.failed(error.localizedDescription))
                case .cancelled:
                    self.listener = nil
                    self.activePort = 0
                    self.notifyState(.stopped)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.handleNewConnection(connection)
            }

            newListener.start(queue: queue)
        } catch {
            notifyState(.failed(error.localizedDescription))
        }
    }

    private func teardownListener() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        activePort = 0
    }

    private func stopOnQueue(notify: Bool = true) {
        teardownListener()
        for ctx in activeConnections.values {
            ctx.idleTimer?.cancel()
            ctx.idleTimer = nil
            ctx.finished = true
            ctx.connection.cancel()
        }
        activeConnections.removeAll()
        if notify {
            notifyState(.stopped)
        }
    }

    private func notifyState(_ state: State) {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(state)
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let context = ConnectionContext(connection: connection)
        let key = ObjectIdentifier(context)
        activeConnections[key] = context
        resetIdleTimer(for: context)
        connection.start(queue: queue)
        receiveNextChunk(context)
    }

    private func resetIdleTimer(for ctx: ConnectionContext) {
        ctx.idleTimer?.cancel()
        guard !ctx.finished else {
            ctx.idleTimer = nil
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.connectionIdleTimeoutSeconds)
        timer.setEventHandler { [weak self, weak ctx] in
            guard let ctx else { return }
            if let self {
                self.closeConnection(ctx)
            } else {
                ctx.idleTimer?.cancel()
                ctx.idleTimer = nil
                ctx.finished = true
                ctx.connection.cancel()
            }
        }
        ctx.idleTimer = timer
        timer.resume()
    }

    private func untrackConnection(_ ctx: ConnectionContext) {
        ctx.idleTimer?.cancel()
        ctx.idleTimer = nil
        activeConnections.removeValue(forKey: ObjectIdentifier(ctx))
    }

    private func closeConnection(_ ctx: ConnectionContext) {
        guard !ctx.finished else {
            untrackConnection(ctx)
            return
        }
        ctx.finished = true
        untrackConnection(ctx)
        ctx.connection.cancel()
    }

    private final class ConnectionContext {
        let connection: NWConnection
        var buffer = Data()
        var headerParsed = false
        var method = "GET"
        var path = "/"
        var queryItems = [String: String]()
        var headers = [String: String]()
        var expectedContentLength: Int?
        var isChunked = false
        var chunkedDecoder: AutoInjectHTTPParser.IncrementalChunkedDecoder?
        var sentContinue = false
        var finished = false
        var idleTimer: DispatchSourceTimer?

        init(connection: NWConnection) {
            self.connection = connection
        }
    }

    private func receiveNextChunk(_ ctx: ConnectionContext) {
        guard !ctx.finished else { return }

        ctx.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                ctx.idleTimer?.cancel()
                ctx.idleTimer = nil
                ctx.finished = true
                ctx.connection.cancel()
                return
            }
            guard !ctx.finished else { return }

            if let data, !data.isEmpty {
                self.resetIdleTimer(for: ctx)
            }

            if !ctx.headerParsed {
                if let data, !data.isEmpty {
                    ctx.buffer.append(data)
                }
                if let sepRange = ctx.buffer.range(of: Self.headerSeparator) {
                    let headerData = ctx.buffer[ctx.buffer.startIndex ..< sepRange.lowerBound]
                    guard let parsed = self.parseRequestHead(headerData) else {
                        self.sendResponse(.error("Malformed HTTP request", statusCode: 400), on: ctx)
                        return
                    }
                    ctx.headerParsed = true
                    ctx.method = parsed.method
                    ctx.path = parsed.path
                    ctx.queryItems = parsed.queryItems
                    ctx.headers = parsed.headers

                    let initialBodyRemainder = Data(ctx.buffer[sepRange.upperBound ..< ctx.buffer.endIndex])
                    ctx.buffer.removeAll(keepingCapacity: false)

                    if let te = ctx.headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
                        ctx.isChunked = true
                        ctx.chunkedDecoder = AutoInjectHTTPParser.IncrementalChunkedDecoder(maxBytes: Self.maxBodyBytes)
                    } else if let lengthStr = ctx.headers["content-length"] {
                        let trimmedLength = lengthStr.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedLength.isEmpty,
                              trimmedLength.allSatisfy(\.isNumber),
                              let length = Int(trimmedLength)
                        else {
                            self.sendResponse(.error("Invalid Content-Length header", statusCode: 400), on: ctx)
                            return
                        }
                        if length < 0 || length > Self.maxBodyBytes {
                            self.sendResponse(.error("Payload too large", statusCode: 413), on: ctx)
                            return
                        }
                        ctx.expectedContentLength = length
                    }

                    if !ctx.sentContinue,
                       let expect = ctx.headers["expect"]?.lowercased(),
                       expect.contains("100-continue")
                    {
                        ctx.sentContinue = true
                        let cont = Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                        ctx.connection.send(content: cont, completion: .contentProcessed { _ in })
                    }

                    if !initialBodyRemainder.isEmpty {
                        if ctx.isChunked {
                            if self.feedChunkedData(initialBodyRemainder, into: ctx) {
                                return
                            }
                        } else {
                            ctx.buffer.append(initialBodyRemainder)
                        }
                    }
                } else if ctx.buffer.count > 65536 {
                    self.sendResponse(.error("HTTP header too large", statusCode: 400), on: ctx)
                    return
                }
            } else if let data, !data.isEmpty {
                if ctx.isChunked {
                    if self.feedChunkedData(data, into: ctx) {
                        return
                    }
                } else {
                    ctx.buffer.append(data)
                }
            }

            if ctx.headerParsed {
                if !ctx.isChunked {
                    if ctx.buffer.count > Self.maxBodyBytes {
                        self.sendResponse(.error("Payload too large", statusCode: 413), on: ctx)
                        return
                    }

                    if let expected = ctx.expectedContentLength {
                        if ctx.buffer.count >= expected {
                            let body = ctx.buffer.count == expected
                                ? ctx.buffer
                                : Data(ctx.buffer.prefix(expected))
                            ctx.buffer.removeAll(keepingCapacity: false)
                            self.dispatchRequest(ctx, body: body)
                            return
                        }
                    } else {
                        // No Content-Length and not chunked
                        if isComplete || ctx.method == "GET" || ctx.method == "HEAD" || ctx.method == "OPTIONS" || ctx.buffer.isEmpty {
                            let body = ctx.buffer
                            ctx.buffer.removeAll(keepingCapacity: false)
                            self.dispatchRequest(ctx, body: body)
                            return
                        }
                    }
                }
            }

            if isComplete || error != nil {
                if error != nil {
                    self.closeConnection(ctx)
                } else if ctx.headerParsed {
                    if ctx.isChunked {
                        self.sendResponse(.error("Incomplete chunked request body", statusCode: 400), on: ctx)
                    } else if let expected = ctx.expectedContentLength, ctx.buffer.count < expected {
                        self.sendResponse(.error("Incomplete request body", statusCode: 400), on: ctx)
                    } else {
                        let body = ctx.buffer
                        ctx.buffer.removeAll(keepingCapacity: false)
                        self.dispatchRequest(ctx, body: body)
                    }
                } else {
                    self.closeConnection(ctx)
                }
                return
            }

            self.receiveNextChunk(ctx)
        }
    }

    /// Feeds incremental bytes into the chunked decoder. Returns `true` if the connection was handled (dispatched or errored).
    private func feedChunkedData(_ data: Data, into ctx: ConnectionContext) -> Bool {
        guard var decoder = ctx.chunkedDecoder else {
            sendResponse(.error("Invalid chunked transfer state", statusCode: 400), on: ctx)
            return true
        }
        let result = decoder.consume(data)
        ctx.chunkedDecoder = decoder
        switch result {
        case .needMoreData:
            return false
        case let .complete(body):
            ctx.chunkedDecoder = nil
            dispatchRequest(ctx, body: body)
            return true
        case let .error(code, message):
            ctx.chunkedDecoder = nil
            sendResponse(.error(message, statusCode: code), on: ctx)
            return true
        }
    }

    private func parseRequestHead(_ data: Data) -> (method: String, path: String, queryItems: [String: String], headers: [String: String])? {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return nil
        }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return nil
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var path = rawTarget
        var queryItems = [String: String]()
        if let components = URLComponents(string: "http://localhost" + rawTarget) {
            path = components.path
            for item in components.queryItems ?? [] {
                queryItems[item.name] = item.value ?? ""
            }
        } else if let qIndex = rawTarget.firstIndex(of: "?") {
            path = String(rawTarget[..<qIndex])
        }

        var headers = [String: String]()
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        return (method, path, queryItems, headers)
    }

    private func dispatchRequest(_ ctx: ConnectionContext, body: Data) {
        guard !ctx.finished else { return }
        ctx.finished = true
        ctx.idleTimer?.cancel()
        ctx.idleTimer = nil

        let request = AutoInjectHTTPRequest(
            method: ctx.method,
            path: ctx.path,
            queryItems: ctx.queryItems,
            headers: ctx.headers,
            body: body
        )

        if request.method == "OPTIONS" {
            let response = AutoInjectHTTPResponse(
                statusCode: 200,
                reasonPhrase: "OK",
                contentType: "text/plain",
                body: Data()
            )
            finishSend(response, on: ctx)
            return
        }

        guard let handler = requestHandler else {
            finishSend(.error("No handler configured", statusCode: 500), on: ctx)
            return
        }

        let connection = ctx.connection
        let key = ObjectIdentifier(ctx)
        handler(request) { [weak self] response in
            Self.sendAndClose(response, on: connection) { [weak self] in
                self?.queue.async { [weak self] in
                    self?.activeConnections.removeValue(forKey: key)
                }
            }
        }
    }

    private func sendResponse(_ response: AutoInjectHTTPResponse, on ctx: ConnectionContext) {
        guard !ctx.finished else { return }
        ctx.finished = true
        ctx.idleTimer?.cancel()
        ctx.idleTimer = nil
        finishSend(response, on: ctx)
    }

    private func finishSend(_ response: AutoInjectHTTPResponse, on ctx: ConnectionContext) {
        let key = ObjectIdentifier(ctx)
        Self.sendAndClose(response, on: ctx.connection) { [weak self] in
            self?.queue.async { [weak self] in
                self?.activeConnections.removeValue(forKey: key)
            }
        }
    }

    private static func sendAndClose(
        _ response: AutoInjectHTTPResponse,
        on connection: NWConnection,
        onFinished: @escaping () -> Void
    ) {
        let data = response.serialized()
        connection.send(content: data, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
            onFinished()
        })
    }
}
