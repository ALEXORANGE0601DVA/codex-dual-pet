using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading.Tasks;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

// Use the OS SQLite library on Windows. Every poll owns its read-only handles
// and releases them on the worker thread before publishing a complete snapshot.
public static class PetTaskStore
{
    const string Lib = "winsqlite3.dll";
    const int ReadOnly = 1, Row = 100, Done = 101;

    [DllImport(Lib)] static extern int sqlite3_open_v2(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string path, out IntPtr db, int flags, IntPtr vfs);
    [DllImport(Lib)] static extern int sqlite3_busy_timeout(IntPtr db, int milliseconds);
    [DllImport(Lib)] static extern int sqlite3_prepare_v2(IntPtr db,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sql, int size, out IntPtr statement, IntPtr tail);
    [DllImport(Lib)] static extern int sqlite3_step(IntPtr statement);
    [DllImport(Lib)] static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
    [DllImport(Lib)] static extern long sqlite3_column_int64(IntPtr statement, int column);
    [DllImport(Lib)] static extern int sqlite3_finalize(IntPtr statement);
    [DllImport(Lib)] static extern int sqlite3_close(IntPtr db);
    delegate int Progress(IntPtr context);
    [DllImport(Lib)] static extern void sqlite3_progress_handler(IntPtr db, int steps, Progress check, IntPtr context);

    public sealed class ThreadState
    {
        public string thread_id, turn_id, status, parent_thread_id;
        public long started_at;
        public bool archived, is_subagent;
    }

    public sealed class Snapshot
    {
        public bool available;
        public readonly List<ThreadState> threads = new List<ThreadState>();
    }

    static string Text(IntPtr stmt, int index) => Marshal.PtrToStringUTF8(sqlite3_column_text(stmt, index));

    static void Check(int code)
    {
        // A busy writer or an interrupted long query is transient. Leave the
        // last fingerprint uncommitted and retry at the normal two-second poll.
        if (code == 5 || code == 6 || code == 9) throw new TimeoutException();
        if (code != 0) throw new InvalidDataException("Task store unavailable.");
    }

    static void Query(string file, string sql, Progress check, Action<IntPtr> consume)
    {
        IntPtr db = IntPtr.Zero, stmt = IntPtr.Zero;
        try {
            Check(sqlite3_open_v2(file, out db, ReadOnly, IntPtr.Zero));
            Check(sqlite3_busy_timeout(db, 800));
            sqlite3_progress_handler(db, 4096, check, IntPtr.Zero);
            Check(sqlite3_prepare_v2(db, sql, -1, out stmt, IntPtr.Zero));
            int rc;
            while ((rc = sqlite3_step(stmt)) == Row) consume(stmt);
            if (rc != Done) Check(rc);
        } finally {
            if (stmt != IntPtr.Zero) sqlite3_finalize(stmt);
            if (db != IntPtr.Zero) sqlite3_close(db);
            GC.KeepAlive(check);
        }
    }

    static string StringField(JsonElement obj, string field) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(field, out var v) &&
        v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    static void ReadSource(ThreadState thread, string source, string kind)
    {
        thread.is_subagent = kind == "subagent" || kind == "agent";
        if (String.IsNullOrWhiteSpace(source) || source.TrimStart()[0] != '{') return;
        try {
            using var doc = JsonDocument.Parse(source);
            if (!doc.RootElement.TryGetProperty("subagent", out var sub) ||
                sub.ValueKind == JsonValueKind.Null || sub.ValueKind == JsonValueKind.False) return;
            thread.is_subagent = true;
            if (sub.ValueKind != JsonValueKind.Object) return;
            sub.TryGetProperty("thread_spawn", out var spawn);
            sub.TryGetProperty("threadSpawn", out var camelSpawn);
            thread.parent_thread_id = StringField(spawn, "parent_thread_id") ??
                StringField(camelSpawn, "parentThreadId") ?? StringField(sub, "parent_thread_id");
        } catch (JsonException) { /* older non-JSON source */ }
    }

    // Preserve the same latest-turn ordering as the portable Node helper.
    const string Latest = @"WITH latest AS (
        SELECT thread_id, turn_id, status, started_at,
          ROW_NUMBER() OVER (PARTITION BY thread_id ORDER BY started_at DESC, rollout_ordinal DESC) AS position
        FROM thread_turns)
        SELECT thread_id, turn_id, status, started_at FROM latest WHERE position=1";

    public static Task<Snapshot> ReadAsync(string home) => Task.Run(() => {
        var clock = Stopwatch.StartNew();
        Progress check = _ => clock.ElapsedMilliseconds >= 2500 ? 1 : 0;
        var latest = new Dictionary<string, ThreadState>(StringComparer.Ordinal);
        try {
            Query(Path.Combine(home, "thread_history_1.sqlite"), Latest, check, stmt => {
                var id = Text(stmt, 0);
                if (String.IsNullOrEmpty(id)) return;
                latest[id] = new ThreadState {
                    thread_id = id, turn_id = Text(stmt, 1), status = Text(stmt, 2),
                    started_at = sqlite3_column_int64(stmt, 3)
                };
            });
            Query(Path.Combine(home, "state_5.sqlite"), "SELECT id, source, thread_source, archived FROM threads", check, stmt => {
                var id = Text(stmt, 0);
                if (id == null || !latest.TryGetValue(id, out var thread)) return;
                thread.archived = sqlite3_column_int64(stmt, 3) == 1;
                ReadSource(thread, Text(stmt, 1), Text(stmt, 2));
            });
            var result = new Snapshot { available = true };
            result.threads.AddRange(latest.Values);
            return result;
        } catch (TimeoutException) { return new Snapshot(); }
    });
}
