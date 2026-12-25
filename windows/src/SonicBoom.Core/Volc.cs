// Doubao (Volcengine) v3 binary frames (app/Speech/VolcProtocol.swift):
//
//   byte 0  version(4) | header size in 4-byte words(4)   → 0x11
//   byte 1  message type(4) | flags(4)                     → e.g. 0x14 = full client request + event
//   byte 2  serialization(4) | compression(4)              → 0x10 = JSON, none
//   byte 3  reserved
//   [sequence int32]        if flags is positive/negative sequence
//   [error code uint32]     if the message type is Error
//   [event int32]           if flags has the event bit
//   [session id: uint32 length + bytes]   for session events
//   [connect id: uint32 length + bytes]   for connection-started/failed/finished replies
//   payload: uint32 length + bytes (JSON for requests/replies, raw audio for audio frames)
// All integers are big-endian.

using System.Text;

namespace SonicBoom;

public static class Volc
{
    public const int FullClientRequest = 0b0001, FullServerResponse = 0b1001, AudioOnlyServer = 0b1011, Error = 0b1111;
    private static readonly int[] MessageTypes = [FullClientRequest, 0b0010, FullServerResponse, AudioOnlyServer, 0b1100, Error];

    public const int StartConnection = 1, FinishConnection = 2, ConnectionStarted = 50, ConnectionFailed = 51, ConnectionFinished = 52,
        StartSession = 100, FinishSession = 102, SessionStarted = 150, SessionCanceled = 151, SessionFinished = 152, SessionFailed = 153,
        TaskRequest = 200, SentenceStart = 350, Response = 352;

    private const int PositiveSequence = 0b0001, NegativeSequence = 0b0011, WithEvent = 0b0100;

    public sealed record Frame(int Type, int? Event = null, string? Session = null)
    {
        public string? Connection { get; init; }
        public uint? ErrorCode { get; init; }
        public byte[] Payload { get; init; } = [];
    }

    private static bool HasSession(int name) => name is not (StartConnection or FinishConnection or ConnectionStarted or ConnectionFailed or ConnectionFinished);
    private static bool HasConnection(int name) => name is ConnectionStarted or ConnectionFailed or ConnectionFinished;

    /// <summary>A client request; tests also encode the server's side with it.</summary>
    public static byte[] Encode(Frame frame)
    {
        using var data = new MemoryStream();
        void Number(uint value) => data.Write([(byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value], 0, 4);
        void Block(byte[] bytes) { Number((uint)bytes.Length); data.Write(bytes, 0, bytes.Length); }
        data.Write([0x11, (byte)(frame.Type << 4 | (frame.Event is null ? 0 : WithEvent)), 0x10, 0], 0, 4);
        if (frame.Type == Error) Number(frame.ErrorCode ?? 0);
        if (frame.Event is { } name)
        {
            Number((uint)name);
            if (HasSession(name)) Block(Encoding.UTF8.GetBytes(frame.Session ?? ""));
            if (HasConnection(name)) Block(Encoding.UTF8.GetBytes(frame.Connection ?? ""));
        }
        Block(frame.Payload);
        return data.ToArray();
    }

    public static byte[] Request(int name, string? session = null, string payload = "{}") =>
        Encode(new(FullClientRequest, name, session) { Payload = Encoding.UTF8.GetBytes(payload) });

    /// <summary>Throws a SpeechException for anything that isn't exactly one frame.</summary>
    public static Frame Decode(byte[] data)
    {
        var at = 0;
        byte[] Take(uint count)
        {
            if (count > data.Length - at) throw SpeechException.Protocol("frame ends early");
            var taken = new byte[count];
            Array.Copy(data, at, taken, 0, (int)count);
            at += (int)count;
            return taken;
        }
        uint Number() => Take(4) is var b ? (uint)(b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]) : 0;
        string Text() => Encoding.UTF8.GetString(Take(Number()));

        var head = Take(4);
        var headerBytes = (head[0] & 0x0F) * 4;
        if (headerBytes < 4) throw SpeechException.Protocol("bad header size");
        Take((uint)headerBytes - 4);
        int type = head[1] >> 4, flags = head[1] & 0x0F;
        if (!MessageTypes.Contains(type)) throw SpeechException.Protocol($"unknown message type {type}");
        if ((head[2] & 0x0F) != 0) throw SpeechException.Protocol("compressed payloads are not supported");
        var frame = new Frame(type);
        if (type == Error) frame = frame with { ErrorCode = Number() };
        else if (flags is PositiveSequence or NegativeSequence) Number();
        if (flags == WithEvent)
        {
            var name = (int)Number();
            frame = frame with { Event = name, Session = HasSession(name) ? Text() : null };
            if (HasConnection(name)) frame = frame with { Connection = Text() };
        }
        frame = frame with { Payload = Take(Number()) };
        return at == data.Length ? frame : throw SpeechException.Protocol("trailing bytes after payload");
    }
}
