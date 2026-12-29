using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

// Read the active flags from an existing Codex control socket. Never start a
// server, subscribe to a thread, include turns, or respond to approval requests.
public static class PetTaskWaitStatus
{
    public static async Task<string[]> ReadAsync(string socketPath)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromMilliseconds(1800));
        var ct = timeout.Token;
        using var handler = new SocketsHttpHandler { UseProxy = false };
        handler.ConnectCallback = async (_, token) => {
            var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            try {
                await socket.ConnectAsync(new UnixDomainSocketEndPoint(socketPath), token);
                return new NetworkStream(socket, ownsSocket: true);
            } catch { socket.Dispose(); throw; }
        };
        using var http = new HttpMessageInvoker(handler);
        using var ws = new ClientWebSocket();
        await ws.ConnectAsync(new Uri("ws://localhost/"), http, ct);
        int nextId = 0;
        async Task Send(object message) {
            byte[] json = JsonSerializer.SerializeToUtf8Bytes(message);
            await ws.SendAsync(new ArraySegment<byte>(json), WebSocketMessageType.Text, true, ct);
        }
        async Task<JsonElement> Call(string method, object args) {
            int id = ++nextId;
            await Send(new { id, method, @params = args });
            byte[] buffer = new byte[8192];
            while (true) {
                using var frame = new MemoryStream();
                WebSocketReceiveResult received;
                do {
                    received = await ws.ReceiveAsync(new ArraySegment<byte>(buffer), ct);
                    if (received.MessageType != WebSocketMessageType.Text || frame.Length + received.Count > 1024 * 1024)
                        throw new InvalidDataException();
                    frame.Write(buffer, 0, received.Count);
                } while (!received.EndOfMessage);
                frame.Position = 0;
                using var json = JsonDocument.Parse(frame);
                var message = json.RootElement;
                if (!message.TryGetProperty("method", out _) && message.TryGetProperty("id", out var responseId) &&
                    responseId.ValueKind == JsonValueKind.Number && responseId.GetInt32() == id)
                    return message.TryGetProperty("result", out var result) ? result.Clone() : default;
            }
        }

        var init = await Call("initialize", new { clientInfo = new { name = "balance_pet", version = "1" } });
        if (init.ValueKind != JsonValueKind.Object) return Array.Empty<string>();
        await Send(new { method = "initialized", @params = new { } });
        var waiting = new List<string>();
        string cursor = null;
        do {
            var page = await Call("thread/loaded/list", new { cursor });
            if (page.ValueKind != JsonValueKind.Object || !page.TryGetProperty("data", out var ids)) break;
            foreach (var entry in ids.EnumerateArray()) {
                string threadId = entry.GetString();
                var read = await Call("thread/read", new { threadId, includeTurns = false });
                if (read.ValueKind != JsonValueKind.Object || !read.TryGetProperty("thread", out var thread) ||
                    !thread.TryGetProperty("status", out var status) || status.ValueKind != JsonValueKind.Object ||
                    !status.TryGetProperty("type", out var type) || type.GetString() != "active" ||
                    !status.TryGetProperty("activeFlags", out var flags)) continue;
                foreach (var flag in flags.EnumerateArray()) {
                    if (flag.GetString() == "waitingOnApproval" || flag.GetString() == "waitingOnUserInput") {
                        waiting.Add(threadId);
                        break;
                    }
                }
            }
            cursor = page.TryGetProperty("nextCursor", out var next) ? next.GetString() : null;
        } while (!string.IsNullOrEmpty(cursor));
        return waiting.ToArray();
    }
}
