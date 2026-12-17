// Doubao (Volcengine) v3 bidirectional TTS binary frames: our own encoder/decoder.
//
// Every frame:
//   byte 0  version(4) | header size in 4-byte words(4)   → 0x11
//   byte 1  message type(4) | flags(4)                     → e.g. 0x14 = full client request + event
//   byte 2  serialization(4) | compression(4)              → 0x10 = JSON, none
//   byte 3  reserved
//   [sequence int32]        if flags is positive/negative sequence
//   [error code uint32]     if message type is Error
//   [event int32]           if flags has the event bit
//   [session id: uint32 length + bytes]   for session events
//   [connect id: uint32 length + bytes]   for connection-started/failed/finished replies
//   payload: uint32 length + bytes (JSON for requests/replies, raw audio for audio frames)
// All integers are big-endian.

import Foundation

enum Volc {
    enum MessageType: UInt8 {
        case fullClientRequest = 0b0001
        case audioOnlyClient = 0b0010
        case fullServerResponse = 0b1001
        case audioOnlyServer = 0b1011
        case frontEndResult = 0b1100
        case error = 0b1111
    }

    enum Event {
        static let startConnection: Int32 = 1
        static let finishConnection: Int32 = 2
        static let connectionStarted: Int32 = 50
        static let connectionFailed: Int32 = 51
        static let connectionFinished: Int32 = 52
        static let startSession: Int32 = 100
        static let cancelSession: Int32 = 101
        static let finishSession: Int32 = 102
        static let sessionStarted: Int32 = 150
        static let sessionCanceled: Int32 = 151
        static let sessionFinished: Int32 = 152
        static let sessionFailed: Int32 = 153
        static let taskRequest: Int32 = 200
        static let ttsSentenceStart: Int32 = 350
        static let ttsSentenceEnd: Int32 = 351
        static let ttsResponse: Int32 = 352
    }

    static let flagPositiveSequence: UInt8 = 0b0001
    static let flagNegativeSequence: UInt8 = 0b0011
    static let flagWithEvent: UInt8 = 0b0100

    struct Frame: Equatable {
        var type: MessageType
        var flags: UInt8
        var serialization: UInt8 = 1
        var compression: UInt8 = 0
        var sequence: Int32?
        var errorCode: UInt32?
        var event: Int32?
        var sessionID: String?
        var connectID: String?
        var payload = Data()
    }

    struct DecodeError: Error, CustomStringConvertible {
        let description: String
    }

    /// Connection-level events carry no session id.
    private static func hasSessionID(_ event: Int32) -> Bool {
        ![Event.startConnection, Event.finishConnection, Event.connectionStarted,
          Event.connectionFailed, Event.connectionFinished].contains(event)
    }

    private static func hasConnectID(_ event: Int32) -> Bool {
        [Event.connectionStarted, Event.connectionFailed, Event.connectionFinished].contains(event)
    }

    /// Encodes a frame. Clients only ever send full client requests with an event.
    static func encode(_ frame: Frame) -> Data {
        var out = Data([0x11, frame.type.rawValue << 4 | frame.flags,
                        frame.serialization << 4 | frame.compression, 0x00])
        if frame.flags == flagPositiveSequence || frame.flags == flagNegativeSequence {
            out.appendInt32(frame.sequence ?? 0)
        }
        if frame.type == .error { out.appendUInt32(frame.errorCode ?? 0) }
        if frame.flags == flagWithEvent, let event = frame.event {
            out.appendInt32(event)
            if hasSessionID(event) { out.appendString(frame.sessionID ?? "") }
            if hasConnectID(event) { out.appendString(frame.connectID ?? "") }
        }
        out.appendUInt32(UInt32(frame.payload.count))
        out.append(frame.payload)
        return out
    }

    static func request(event: Int32, sessionID: String? = nil, payload: Data = Data("{}".utf8)) -> Data {
        encode(Frame(type: .fullClientRequest, flags: flagWithEvent, event: event,
                     sessionID: sessionID, payload: payload))
    }

    static func decode(_ data: Data) throws -> Frame {
        var reader = ByteReader(data)
        let versionAndSize = try reader.byte()
        let typeAndFlags = try reader.byte()
        let serializationAndCompression = try reader.byte()
        let headerBytes = Int(versionAndSize & 0x0F) * 4
        guard headerBytes >= 4 else { throw DecodeError(description: "bad header size") }
        try reader.skip(headerBytes - 3)
        guard let type = MessageType(rawValue: typeAndFlags >> 4) else {
            throw DecodeError(description: "unknown message type \(typeAndFlags >> 4)")
        }
        var frame = Frame(type: type, flags: typeAndFlags & 0x0F,
                          serialization: serializationAndCompression >> 4,
                          compression: serializationAndCompression & 0x0F)
        if type == .error {
            frame.errorCode = try reader.uint32()
        } else if frame.flags == flagPositiveSequence || frame.flags == flagNegativeSequence {
            frame.sequence = try reader.int32()
        }
        if frame.flags == flagWithEvent {
            let event = try reader.int32()
            frame.event = event
            if hasSessionID(event) { frame.sessionID = try reader.string() }
            if hasConnectID(event) { frame.connectID = try reader.string() }
        }
        frame.payload = try reader.bytes(Int(try reader.uint32()))
        guard reader.isAtEnd else { throw DecodeError(description: "trailing bytes after payload") }
        guard frame.compression == 0 else { throw DecodeError(description: "compressed payloads are not supported") }
        return frame
    }

    private struct ByteReader {
        private let data: Data
        private var offset: Int

        init(_ data: Data) { self.data = data; offset = data.startIndex }

        var isAtEnd: Bool { offset == data.endIndex }

        mutating func bytes(_ count: Int) throws -> Data {
            guard count >= 0, data.endIndex - offset >= count else {
                throw DecodeError(description: "frame ends early")
            }
            defer { offset += count }
            return data.subdata(in: offset..<offset + count)
        }

        mutating func skip(_ count: Int) throws { _ = try bytes(count) }
        mutating func byte() throws -> UInt8 { try bytes(1)[0] }

        mutating func uint32() throws -> UInt32 {
            try bytes(4).reduce(0) { $0 << 8 | UInt32($1) }
        }

        mutating func int32() throws -> Int32 { Int32(bitPattern: try uint32()) }

        mutating func string() throws -> String {
            String(decoding: try bytes(Int(try uint32())), as: UTF8.self)
        }
    }
}

private extension Data {
    mutating func appendUInt32(_ value: UInt32) {
        append(contentsOf: [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF),
                            UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    mutating func appendInt32(_ value: Int32) { appendUInt32(UInt32(bitPattern: value)) }

    mutating func appendString(_ value: String) {
        let bytes = Data(value.utf8)
        appendUInt32(UInt32(bytes.count))
        append(bytes)
    }
}
