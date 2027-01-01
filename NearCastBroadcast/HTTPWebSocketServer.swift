import CryptoKit
import Foundation
import Network

struct StreamConfigUpdate {
    var maxDimension: Int?
    var fps: Int?
    var bitrateMbps: Double?
    var jpegQuality: Double?
}

struct ServerStatusSnapshot {
    var width: Int
    var height: Int
    var fps: Int
    var actualFps: Double
    var bitrateMbps: Double
    var orientation: Int
    var maxDimension: Int
}

/// Single-port (8080) HTTP/1.1 + MJPEG + RFC 6455 WebSocket server running inside
/// the ReplayKit Broadcast Upload Extension using Network.framework.
final class HTTPWebSocketServer {
    private let port: UInt16
    private let queue = DispatchQueue(label: "com.jinn1ng.nearcast.server")
    private var listener: NWListener?

    private var pendingConnections: [ObjectIdentifier: PendingHTTPConnection] = [:]
    private var wsClients: [ObjectIdentifier: WSClient] = [:]
    private var mjpegClients: [ObjectIdentifier: MJPEGClient] = [:]

    // Cached stream state for instant viewer join even when iPhone screen is static
    private var cachedInitSegment: Data?
    private var cachedInitMIME: String?
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0
    private var cachedOrientation: Int = 0
    private var cachedLastKeyframeAVCC: Data?
    private var cachedLastJPEG: Data?

    var onRequestKeyFrame: (() -> Void)?
    var onConfigUpdate: ((StreamConfigUpdate) -> Void)?
    var statusProvider: (() -> ServerStatusSnapshot)?

    // Lock-free-ish atomic counters updated on server queue, read by SampleHandler
    private let countLock = NSLock()
    private var _h264ViewerCount: Int = 0
    private var _mjpegViewerCount: Int = 0
    private var _audioViewerCount: Int = 0

    var h264ViewerCount: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return _h264ViewerCount
    }

    var mjpegViewerCount: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return _mjpegViewerCount
    }

    var audioViewerCount: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return _audioViewerCount
    }

    init(port: UInt16 = 8080) {
        self.port = port
    }

    func start() throws {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true
        tcpOptions.enableKeepalive = true

        let params = NWParameters(tls: nil, tcp: tcpOptions)
        params.allowLocalEndpointReuse = true
        params.includePeerToPeer = true

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "NearCastServer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port"])
        }

        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: "NearCast", type: "_nearcast._tcp")
        listener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for (_, pending) in pendingConnections {
                pending.connection.cancel()
            }
            pendingConnections.removeAll()
            for (_, ws) in wsClients {
                ws.connection.cancel()
            }
            wsClients.removeAll()
            for (_, mj) in mjpegClients {
                mj.connection.cancel()
            }
            mjpegClients.removeAll()
            refreshCountsLocked()
        }
    }

    // MARK: - Media Broadcast Methods

    func updateInitSegment(_ initData: Data, mime: String, width: Int, height: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.cachedInitSegment = initData
            self.cachedInitMIME = mime
            self.cachedWidth = width
            self.cachedHeight = height
            self.cachedLastKeyframeAVCC = nil

            for (_, client) in self.wsClients where client.wantsH264 {
                client.resetVideoTimeline()
                self.sendInitToClient(client)
            }
        }
    }

    func updateOrientation(_ degrees: Int) {
        queue.async { [weak self] in
            guard let self = self, degrees != self.cachedOrientation else { return }
            self.cachedOrientation = degrees
            let json = "{\"type\":\"orientation\",\"deg\":\(degrees)}"
            let frame = Self.makeWebSocketTextFrame(json)
            for (_, client) in self.wsClients {
                client.sendFrame(frame)
            }
        }
    }

    func broadcastEncodedFrame(avccData: Data, isKeyframe: Bool, ptsSeconds: Double) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if isKeyframe {
                self.cachedLastKeyframeAVCC = avccData
            }
            guard !self.wsClients.isEmpty else { return }

            var needKeyFrameRequest = false
            for (_, client) in self.wsClients where client.wantsH264 {
                if !client.hasSentInit {
                    self.sendInitToClient(client)
                }
                guard client.hasSentInit else { continue }

                if client.pendingSends >= 3 {
                    if !isKeyframe || client.pendingSends >= 5 {
                        client.awaitingKeyframe = true
                        needKeyFrameRequest = true
                        continue
                    }
                }

                if client.awaitingKeyframe {
                    guard isKeyframe else { continue }
                    client.awaitingKeyframe = false
                }

                let duration = client.computeFrameDuration(ptsSeconds: ptsSeconds)
                let segment = FMP4Muxer.makeMediaSegment(
                    avccData: avccData,
                    isKeyframe: isKeyframe,
                    sequenceNumber: client.sequenceNumber,
                    baseDecodeTime: client.nextDTS,
                    duration: duration
                )
                client.sequenceNumber &+= 1
                client.nextDTS &+= UInt64(duration)

                var payload = Data(capacity: 1 + segment.count)
                payload.append(0x02)
                payload.append(segment)
                client.sendFrame(Self.makeWebSocketBinaryFrame(payload))
            }

            if needKeyFrameRequest {
                self.onRequestKeyFrame?()
            }
        }
    }

    func broadcastJPEG(_ jpegData: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.cachedLastJPEG = jpegData
            guard !self.mjpegClients.isEmpty else { return }

            let header = "--nearcastframe\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpegData.count)\r\n\r\n"
            var packet = Data(header.utf8)
            packet.append(jpegData)
            packet.append(Data("\r\n".utf8))

            for (_, client) in self.mjpegClients {
                client.sendIfIdle(packet)
            }
        }
    }

    func broadcastAudioPacket(_ packet: Data) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let frame = Self.makeWebSocketBinaryFrame(packet)
            for (_, client) in self.wsClients where client.audioEnabled && client.pendingSends < 4 {
                client.sendFrame(frame)
            }
        }
    }

    // MARK: - Connection Lifecycle

    private func acceptConnection(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let pending = PendingHTTPConnection(connection: connection)
        pendingConnections[id] = pending

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.cleanupConnection(id: id)
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveHTTPHeaders(id: id)
    }

    private func receiveHTTPHeaders(id: ObjectIdentifier) {
        guard let pending = pendingConnections[id] else { return }
        pending.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self = self, let pending = self.pendingConnections[id] else { return }
            if let data = data, !data.isEmpty {
                pending.buffer.append(data)
            }

            if let headerEnd = pending.buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = pending.buffer.subdata(in: 0..<headerEnd.lowerBound)
                let bodyStart = headerEnd.upperBound
                let headerText = String(decoding: headerData, as: UTF8.self)
                let lines = headerText.components(separatedBy: "\r\n")
                let contentLength = Self.parseContentLength(lines: lines)

                if pending.buffer.count - bodyStart < contentLength && !isComplete && error == nil {
                    self.receiveHTTPHeaders(id: id)
                    return
                }

                let bodyData = contentLength > 0
                    ? pending.buffer.subdata(in: bodyStart..<min(pending.buffer.count, bodyStart + contentLength))
                    : Data()

                self.pendingConnections.removeValue(forKey: id)
                self.handleHTTPRequest(
                    connection: pending.connection,
                    requestLines: lines,
                    body: bodyData
                )
                return
            }

            if isComplete || error != nil || pending.buffer.count > 65_536 {
                pending.connection.cancel()
                self.pendingConnections.removeValue(forKey: id)
                return
            }

            self.receiveHTTPHeaders(id: id)
        }
    }

    private func handleHTTPRequest(connection: NWConnection, requestLines: [String], body: Data) {
        guard let requestLine = requestLines.first else {
            connection.cancel()
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            connection.cancel()
            return
        }
        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?").first.map(String.init) ?? "/"

        var headers: [String: String] = [:]
        for line in requestLines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        switch (method, path) {
        case ("GET", "/"), ("GET", "/index.html"):
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: Data(WebPlayerHTML.indexHTML.utf8)
            )

        case ("GET", "/manifest.json"):
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/manifest+json; charset=utf-8",
                body: Data(WebPlayerHTML.manifestJSON.utf8)
            )

        case ("GET", "/icon.svg"):
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "image/svg+xml; charset=utf-8",
                body: Data(WebPlayerHTML.iconSVG.utf8)
            )

        case ("GET", "/api/status"), ("GET", "/health"):
            let snap = statusProvider?() ?? ServerStatusSnapshot(
                width: cachedWidth,
                height: cachedHeight,
                fps: 60,
                actualFps: 0,
                bitrateMbps: 10,
                orientation: cachedOrientation,
                maxDimension: 1920
            )
            let obj: [String: Any] = [
                "live": true,
                "width": snap.width,
                "height": snap.height,
                "fps": snap.fps,
                "actualFps": snap.actualFps,
                "bitrateMbps": snap.bitrateMbps,
                "h264Viewers": h264ViewerCount,
                "mjpegViewers": mjpegViewerCount,
                "audioViewers": audioViewerCount,
                "orientation": snap.orientation,
                "maxDimension": snap.maxDimension
            ]
            let json = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{\"live\":true}".utf8)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                body: json
            )

        case ("POST", "/api/config"):
            applyJSONConfigData(body)
            sendHTTPResponse(
                connection: connection,
                status: "200 OK",
                contentType: "application/json; charset=utf-8",
                body: Data("{\"ok\":true}".utf8)
            )

        case ("OPTIONS", _):
            let resp = "HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })

        case ("GET", "/mjpeg"):
            upgradeToMJPEG(connection: connection)

        case ("GET", "/ws"):
            if let wsKey = headers["sec-websocket-key"], !wsKey.isEmpty {
                upgradeToWebSocket(connection: connection, clientKey: wsKey)
            } else {
                sendHTTPResponse(
                    connection: connection,
                    status: "400 Bad Request",
                    contentType: "text/plain",
                    body: Data("Missing Sec-WebSocket-Key".utf8)
                )
            }

        default:
            sendHTTPResponse(
                connection: connection,
                status: "404 Not Found",
                contentType: "text/plain; charset=utf-8",
                body: Data("Not Found".utf8)
            )
        }
    }

    private func sendHTTPResponse(connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-cache, no-store\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - MJPEG Upgrade

    private func upgradeToMJPEG(connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        let client = MJPEGClient(connection: connection)
        mjpegClients[id] = client
        refreshCountsLocked()

        let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=nearcastframe\r\nCache-Control: no-cache, no-store\r\nPragma: no-cache\r\nConnection: keep-alive\r\n\r\n"
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.cleanupConnection(id: id)
                return
            }
            // Send cached frame immediately so static screens appear instantaneously
            if let jpeg = self?.cachedLastJPEG {
                let frameHeader = "--nearcastframe\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n"
                var packet = Data(frameHeader.utf8)
                packet.append(jpeg)
                packet.append(Data("\r\n".utf8))
                client.sendIfIdle(packet)
            }
        })

        // Detect disconnect
        receiveUntilClose(connection: connection, id: id)
    }

    private func receiveUntilClose(connection: NWConnection, id: ObjectIdentifier) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                self?.cleanupConnection(id: id)
            } else {
                self?.receiveUntilClose(connection: connection, id: id)
            }
        }
    }

    // MARK: - WebSocket Upgrade & Framing (RFC 6455)

    private func upgradeToWebSocket(connection: NWConnection, clientKey: String) {
        let magic = "256EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((clientKey + magic).utf8))
        let acceptKey = Data(digest).base64EncodedString()

        let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(acceptKey)\r\n\r\n"

        let id = ObjectIdentifier(connection)
        let client = WSClient(connection: connection) { [weak self] in
            self?.cleanupConnection(id: id)
        }
        wsClients[id] = client
        refreshCountsLocked()

        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if error != nil {
                self.cleanupConnection(id: id)
                return
            }

            // Send initial orientation + init segment + cached keyframe for instant display on static screens
            let orientJSON = "{\"type\":\"orientation\",\"deg\":\(self.cachedOrientation)}"
            client.sendFrame(Self.makeWebSocketTextFrame(orientJSON))

            if self.cachedInitSegment != nil {
                self.sendInitToClient(client)
                if let cachedKF = self.cachedLastKeyframeAVCC {
                    let seg = FMP4Muxer.makeMediaSegment(
                        avccData: cachedKF,
                        isKeyframe: true,
                        sequenceNumber: client.sequenceNumber,
                        baseDecodeTime: client.nextDTS,
                        duration: 1500
                    )
                    client.sequenceNumber &+= 1
                    client.nextDTS &+= 1500
                    var payload = Data(capacity: 1 + seg.count)
                    payload.append(0x02)
                    payload.append(seg)
                    client.sendFrame(Self.makeWebSocketBinaryFrame(payload))
                }
            }

            // Request a fresh live IDR keyframe so motion resumes seamlessly
            client.awaitingKeyframe = true
            self.onRequestKeyFrame?()
            self.receiveWebSocketData(id: id)
        })
    }

    private func sendInitToClient(_ client: WSClient) {
        guard let initSeg = cachedInitSegment, let mime = cachedInitMIME else { return }
        let escapedMime = mime.replacingOccurrences(of: "\"", with: "\\\"")
        let meta = "{\"type\":\"init\",\"mime\":\"\(escapedMime)\",\"width\":\(cachedWidth),\"height\":\(cachedHeight),\"orientation\":\(cachedOrientation)}"
        client.sendFrame(Self.makeWebSocketTextFrame(meta))

        var payload = Data(capacity: 1 + initSeg.count)
        payload.append(0x01)
        payload.append(initSeg)
        client.sendFrame(Self.makeWebSocketBinaryFrame(payload))
        client.hasSentInit = true
        client.awaitingKeyframe = true
    }

    private func receiveWebSocketData(id: ObjectIdentifier) {
        guard let client = wsClients[id] else { return }
        client.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self = self, let client = self.wsClients[id] else { return }
            if let data = data, !data.isEmpty {
                client.receiveBuffer.append(data)
                self.parseWebSocketFrames(id: id, client: client)
            }
            if isComplete || error != nil {
                self.cleanupConnection(id: id)
            } else {
                self.receiveWebSocketData(id: id)
            }
        }
    }

    private func parseWebSocketFrames(id: ObjectIdentifier, client: WSClient) {
        while client.receiveBuffer.count >= 2 {
            let b0 = client.receiveBuffer[0]
            let b1 = client.receiveBuffer[1]
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var payloadLen = UInt64(b1 & 0x7F)
            var offset = 2

            if payloadLen == 126 {
                guard client.receiveBuffer.count >= 4 else { return }
                payloadLen = UInt64(client.receiveBuffer[2]) << 8 | UInt64(client.receiveBuffer[3])
                offset = 4
            } else if payloadLen == 127 {
                guard client.receiveBuffer.count >= 10 else { return }
                payloadLen = 0
                for i in 0..<8 {
                    payloadLen = (payloadLen << 8) | UInt64(client.receiveBuffer[2 + i])
                }
                offset = 10
            }

            guard payloadLen <= 65_536 else {
                cleanupConnection(id: id)
                return
            }

            let maskLen = masked ? 4 : 0
            let totalLen = offset + maskLen + Int(payloadLen)
            guard client.receiveBuffer.count >= totalLen else { return }

            var payload = Data(count: Int(payloadLen))
            if masked {
                let mask = [
                    client.receiveBuffer[offset],
                    client.receiveBuffer[offset + 1],
                    client.receiveBuffer[offset + 2],
                    client.receiveBuffer[offset + 3]
                ]
                let dataStart = offset + 4
                for i in 0..<Int(payloadLen) {
                    payload[i] = client.receiveBuffer[dataStart + i] ^ mask[i % 4]
                }
            } else {
                payload = client.receiveBuffer.subdata(in: offset..<totalLen)
            }

            client.receiveBuffer.removeSubrange(0..<totalLen)

            switch opcode {
            case 0x1: // Text command
                handleClientTextMessage(client: client, data: payload)
            case 0x8: // Close
                client.sendFrame(Self.makeWebSocketFrame(opcode: 0x8, payload: Data()))
                cleanupConnection(id: id)
                return
            case 0x9: // Ping -> Pong
                client.sendFrame(Self.makeWebSocketFrame(opcode: 0xA, payload: payload))
            default:
                break
            }
        }
    }

    private func handleClientTextMessage(client: WSClient, data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        switch type {
        case "audio":
            if let enabled = obj["enabled"] as? Bool {
                client.audioEnabled = enabled
                refreshCountsLocked()
            }
        case "mode":
            if let mode = obj["mode"] as? String {
                let wantH264 = (mode == "h264")
                if client.wantsH264 != wantH264 {
                    client.wantsH264 = wantH264
                    if wantH264 {
                        client.resetVideoTimeline()
                        sendInitToClient(client)
                        onRequestKeyFrame?()
                    }
                    refreshCountsLocked()
                }
            }
        case "keyframe":
            client.awaitingKeyframe = true
            onRequestKeyFrame?()
        case "config":
            applyJSONConfigObject(obj)
        default:
            break
        }
    }

    private func applyJSONConfigData(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        applyJSONConfigObject(obj)
    }

    private func applyJSONConfigObject(_ obj: [String: Any]) {
        var update = StreamConfigUpdate()
        if let md = obj["maxDimension"] as? Int { update.maxDimension = md }
        if let fps = obj["fps"] as? Int { update.fps = fps }
        if let mbps = obj["bitrateMbps"] as? Double { update.bitrateMbps = mbps }
        else if let mbpsInt = obj["bitrateMbps"] as? Int { update.bitrateMbps = Double(mbpsInt) }
        if let q = obj["jpegQuality"] as? Double { update.jpegQuality = q }
        onConfigUpdate?(update)
    }

    private func cleanupConnection(id: ObjectIdentifier) {
        if let pending = pendingConnections.removeValue(forKey: id) {
            pending.connection.cancel()
        }
        if let ws = wsClients.removeValue(forKey: id) {
            ws.connection.cancel()
        }
        if let mj = mjpegClients.removeValue(forKey: id) {
            mj.connection.cancel()
        }
        refreshCountsLocked()
    }

    private func refreshCountsLocked() {
        let h264 = wsClients.values.filter { $0.wantsH264 }.count
        let mjpeg = mjpegClients.count
        let audio = wsClients.values.filter { $0.audioEnabled }.count
        countLock.lock()
        _h264ViewerCount = h264
        _mjpegViewerCount = mjpeg
        _audioViewerCount = audio
        countLock.unlock()
    }

    // MARK: - Helpers

    private static func parseContentLength(lines: [String]) -> Int {
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                let raw = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(raw) ?? 0
            }
        }
        return 0
    }

    private static func makeWebSocketTextFrame(_ text: String) -> Data {
        makeWebSocketFrame(opcode: 0x1, payload: Data(text.utf8))
    }

    private static func makeWebSocketBinaryFrame(_ payload: Data) -> Data {
        makeWebSocketFrame(opcode: 0x2, payload: payload)
    }

    private static func makeWebSocketFrame(opcode: UInt8, payload: Data) -> Data {
        let count = payload.count
        var header = Data(capacity: 10)
        header.append(0x80 | (opcode & 0x0F))

        if count < 126 {
            header.append(UInt8(count))
        } else if count <= Int(UInt16.max) {
            header.append(126)
            var len16 = UInt16(count).bigEndian
            Swift.withUnsafeBytes(of: &len16) { header.append(contentsOf: $0) }
        } else {
            header.append(127)
            var len64 = UInt64(count).bigEndian
            Swift.withUnsafeBytes(of: &len64) { header.append(contentsOf: $0) }
        }

        var frame = Data(capacity: header.count + count)
        frame.append(header)
        frame.append(payload)
        return frame
    }
}

private final class PendingHTTPConnection {
    let connection: NWConnection
    var buffer = Data()

    init(connection: NWConnection) {
        self.connection = connection
    }
}

private final class MJPEGClient {
    let connection: NWConnection
    private var isSending = false

    init(connection: NWConnection) {
        self.connection = connection
    }

    func sendIfIdle(_ data: Data) {
        guard !isSending else { return }
        isSending = true
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.isSending = false
        })
    }
}

private final class WSClient {
    let connection: NWConnection
    let onError: () -> Void

    var receiveBuffer = Data()
    var wantsH264: Bool = true
    var audioEnabled: Bool = false
    var hasSentInit: Bool = false
    var awaitingKeyframe: Bool = true
    var sequenceNumber: UInt32 = 1
    var nextDTS: UInt64 = 0
    var lastFramePTS: Double?
    var pendingSends: Int = 0

    init(connection: NWConnection, onError: @escaping () -> Void) {
        self.connection = connection
        self.onError = onError
    }

    func resetVideoTimeline() {
        hasSentInit = false
        awaitingKeyframe = true
        sequenceNumber = 1
        nextDTS = 0
        lastFramePTS = nil
    }

    func computeFrameDuration(ptsSeconds: Double) -> UInt32 {
        defer { lastFramePTS = ptsSeconds }
        guard let prev = lastFramePTS else {
            return 1500 // 1/60s at 90kHz
        }
        let delta = ptsSeconds - prev
        // Clamp idle screen gaps so Safari MSE timeline stays contiguous without stalling
        let clamped = max(0.014, min(0.080, delta))
        return UInt32((clamped * Double(FMP4Muxer.timescale)).rounded())
    }

    func sendFrame(_ data: Data) {
        pendingSends += 1
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            self.pendingSends = max(0, self.pendingSends - 1)
            if error != nil {
                self.onError()
            }
        })
    }
}
