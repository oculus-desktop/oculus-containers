/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* A small HTTP/1.1 client for Podman's API socket: one connection per request, "Connection: close" */
namespace Podman {
    public errordomain ApiError {
        /* The socket is missing or refuses connections: Podman is not running for this person */
        UNAVAILABLE,
        /* The service answered with something that is not HTTP */
        PROTOCOL,
        /* An error status; the message is the service's own */
        FAILED,
        NOT_FOUND,
        CONFLICT
    }

    public delegate void DataFunc (Bytes chunk);

    public class Response : Object {
        public uint status { get; set; }
        public HashTable<string, string> headers { get; set; default = new HashTable<string, string> (str_hash, str_equal); }
        public Bytes body { get; set; default = new Bytes (new uint8[0]); }

        public string text () {
            var copy = new uint8[body.length + 1];
            Memory.copy (copy, body.get_data (), body.length);
            return (string) copy;
        }

        public Json.Node? json () throws GLib.Error {
            if (body.length == 0) {
                return null;
            }
            var parser = new Json.Parser ();
            parser.load_from_data (text ());
            return parser.get_root ();
        }
    }

    /* Waits in the main loop until the socket can be read (IN) or written (OUT) */
    public async void wait_for (Socket socket, IOCondition condition, Cancellable? cancellable) throws GLib.Error {
        var source = socket.create_source (condition | IOCondition.HUP | IOCondition.ERR, cancellable);
        source.set_callback ((ready, ready_condition) => {
            wait_for.callback ();
            return Source.REMOVE;
        });
        source.attach (MainContext.get_thread_default ());
        yield;
        source.destroy ();
        if (cancellable != null) {
            cancellable.set_error_if_cancelled ();
        }
    }

    /* Buffered reading for HTTP: lines, exact counts, or whatever has arrived. One receive per fill, so an answer that
     * the service has not closed yet is handled as soon as it is there. */
    public class Reader : Object {
        private Socket socket;
        private ByteArray buffer = new ByteArray ();
        private bool finished = false;

        public Reader (Socket socket) {
            this.socket = socket;
        }

        private async bool fill (Cancellable? cancellable) throws GLib.Error {
            while (!finished) {
                var data = new uint8[16384];
                try {
                    var n = socket.receive (data, cancellable);
                    if (n == 0) {
                        finished = true;
                        return false;
                    }
                    buffer.append (data[0:n]);
                    return true;
                } catch (IOError.WOULD_BLOCK e) {
                    yield wait_for (socket, IOCondition.IN, cancellable);
                }
            }
            return false;
        }

        private Bytes take (size_t n) {
            var bytes = new Bytes (buffer.data[0:n]);
            buffer.remove_range (0, (uint) n);
            return bytes;
        }

        /* One line without its line ending, or null at the end of the stream */
        public async string? read_line (Cancellable? cancellable = null) throws GLib.Error {
            var searched = 0;
            while (true) {
                for (var i = searched; i < buffer.len; i++) {
                    if (buffer.data[i] == '\n') {
                        var line = take (i + 1);
                        var text = new uint8[line.length + 1];
                        Memory.copy (text, line.get_data (), line.length);
                        var result = (string) text;
                        return result.has_suffix ("\r\n") ? result.substring (0, result.length - 2) :
                               result.substring (0, result.length - 1);
                    }
                }
                searched = (int) buffer.len;
                if (!yield fill (cancellable)) {
                    if (buffer.len == 0) {
                        return null;
                    }
                    var rest = take (buffer.len);
                    var text = new uint8[rest.length + 1];
                    Memory.copy (text, rest.get_data (), rest.length);
                    return (string) text;
                }
            }
        }

        /* Up to max bytes: what is buffered, else the next read. Empty at the end of the stream. */
        public async Bytes read_some (size_t max, Cancellable? cancellable = null) throws GLib.Error {
            if (buffer.len == 0 && !(yield fill (cancellable))) {
                return new Bytes (new uint8[0]);
            }
            return take (size_t.min (max, buffer.len));
        }
    }

    /* A connection after the service agreed to leave HTTP, as an exec session does */
    public class Upgraded : Object {
        public SocketConnection connection { get; set; }
        /* Reads through the buffer that already holds bytes that followed the headers */
        public Reader input { get; set; }

        /* Sends all of it, waiting while the service is not taking more */
        public async void write (Bytes data, Cancellable? cancellable = null) throws GLib.Error {
            var socket = connection.socket;
            var sent = 0;
            while (sent < data.length) {
                try {
                    sent += (int) socket.send (data.get_data ()[sent:data.length], cancellable);
                } catch (IOError.WOULD_BLOCK e) {
                    yield wait_for (socket, IOCondition.OUT, cancellable);
                }
            }
        }
    }

    public class Http : Object {
        public string socket_path { get; construct; }

        public Http (string socket_path) {
            Object (socket_path: socket_path);
        }

        /* $XDG_RUNTIME_DIR/podman/podman.sock, also for a program inside Flatpak (xdg-run/podman is mapped there) */
        public static string default_socket_path () {
            var override = Environment.get_variable ("CONTAINERS_PODMAN_SOCKET");
            if (override != null && override != "") {
                return override;
            }
            return Path.build_filename (Environment.get_user_runtime_dir (), "podman", "podman.sock");
        }

        /* connect() to a local socket returns at once (a socket-activated service is woken by it), so it is not
         * worth GSocketClient's asynchronous connect, which stalls here when no session bus is around */
        private SocketConnection open_connection (Cancellable? cancellable) throws GLib.Error {
            try {
                var socket = new Socket (SocketFamily.UNIX, SocketType.STREAM, SocketProtocol.DEFAULT);
                socket.connect (new UnixSocketAddress (socket_path), cancellable);
                // Reads wait in the main loop, not in a blocked thread
                socket.blocking = false;
                return (SocketConnection) SocketConnection.factory_create_connection (socket);
            } catch (IOError.CANCELLED e) {
                throw e;
            } catch (GLib.Error e) {
                throw new ApiError.UNAVAILABLE ("%s", e.message);
            }
        }

        private static Bytes build_request (string method, string path, Bytes? body, string? content_type,
                                            string[]? extra_headers, bool upgrade) {
            var head = new StringBuilder ();
            head.append_printf ("%s %s HTTP/1.1\r\nHost: d\r\nUser-Agent: oculus-containers\r\n", method, path);
            if (upgrade) {
                head.append ("Connection: Upgrade\r\nUpgrade: tcp\r\n");
            } else {
                head.append ("Connection: close\r\n");
            }
            if (content_type != null) {
                head.append_printf ("Content-Type: %s\r\n", content_type);
            }
            if (body != null) {
                head.append_printf ("Content-Length: %zu\r\n", body.length);
            }
            if (extra_headers != null) {
                foreach (unowned var line in extra_headers) {
                    head.append_printf ("%s\r\n", line);
                }
            }
            head.append ("\r\n");
            var bytes = new ByteArray ();
            bytes.append (head.str.data);
            if (body != null) {
                bytes.append (body.get_data ());
            }
            return ByteArray.free_to_bytes ((owned) bytes);
        }

        /* A request is a few hundred bytes into a local socket: written at once, so there is nothing to wait for */
        private Reader send (SocketConnection connection, Bytes request,
                             Cancellable? cancellable) throws GLib.Error {
            size_t written;
            connection.output_stream.write_all (request.get_data (), out written, cancellable);
            return new Reader (connection.socket);
        }

        private static async Response read_head (Reader input, Cancellable? cancellable) throws GLib.Error {
            var response = new Response ();
            var status_line = yield input.read_line (cancellable);
            if (status_line == null) {
                throw new ApiError.PROTOCOL ("The service closed the connection");
            }
            var parts = status_line.split (" ", 3);
            if (parts.length < 2 || !parts[0].has_prefix ("HTTP/")) {
                throw new ApiError.PROTOCOL ("Not an HTTP answer");
            }
            response.status = (uint) int.parse (parts[1]);
            while (true) {
                var line = yield input.read_line (cancellable);
                if (line == null || line == "") {
                    break;
                }
                var colon = line.index_of_char (':');
                if (colon > 0) {
                    response.headers.replace (line.substring (0, colon).down (), line.substring (colon + 1).strip ());
                }
            }
            return response;
        }

        /* Exactly n bytes, or fewer at the end of the stream */
        private static async Bytes read_exactly (Reader input, size_t n,
                                                 Cancellable? cancellable) throws GLib.Error {
            var all = new ByteArray ();
            while (all.len < n) {
                var piece = yield input.read_some (n - all.len, cancellable);
                if (piece.length == 0) {
                    break;
                }
                all.append (piece.get_data ());
            }
            return ByteArray.free_to_bytes ((owned) all);
        }

        /* Hands the body over piece by piece: de-chunked, in the order it arrives */
        private static async void read_body (Reader input, Response head, DataFunc on_data,
                                             Cancellable? cancellable) throws GLib.Error {
            if (head.status == 204 || head.status == 304 || head.status == 101) {
                return;
            }
            var encoding = head.headers.lookup ("transfer-encoding");
            if (encoding != null && encoding.down ().contains ("chunked")) {
                while (true) {
                    var size_line = yield input.read_line (cancellable);
                    if (size_line == null) {
                        return;
                    }
                    var semicolon = size_line.index_of_char (';');
                    if (semicolon >= 0) {
                        size_line = size_line.substring (0, semicolon);
                    }
                    var size = (size_t) uint64.parse (size_line.strip (), 16);
                    if (size == 0) {
                        // Trailers, up to the empty line
                        while (true) {
                            var trailer = yield input.read_line (cancellable);
                            if (trailer == null || trailer == "") {
                                break;
                            }
                        }
                        return;
                    }
                    var chunk = yield read_exactly (input, size, cancellable);
                    if (chunk.length > 0) {
                        on_data (chunk);
                    }
                    yield input.read_line (cancellable);
                    if (chunk.length < size) {
                        return;
                    }
                }
            }
            var content_length = head.headers.lookup ("content-length");
            if (content_length != null) {
                var remaining = (size_t) uint64.parse (content_length);
                while (remaining > 0) {
                    var piece = yield input.read_some (size_t.min (remaining, 65536), cancellable);
                    if (piece.length == 0) {
                        return;
                    }
                    remaining -= piece.length;
                    on_data (piece);
                }
                return;
            }
            while (true) {
                var piece = yield input.read_some (65536, cancellable);
                if (piece.length == 0) {
                    return;
                }
                on_data (piece);
            }
        }

        public async Response request (string method, string path, Bytes? body = null, string? content_type = null,
                                       string[]? extra_headers = null, Cancellable? cancellable = null) throws GLib.Error {
            var connection = open_connection (cancellable);
            try {
                var input = send (connection, build_request (method, path, body, content_type, extra_headers,
                                                                   false), cancellable);
                var response = yield read_head (input, cancellable);
                var collected = new ByteArray ();
                yield read_body (input, response, (chunk) => { collected.append (chunk.get_data ()); }, cancellable);
                response.body = ByteArray.free_to_bytes ((owned) collected);
                return response;
            } finally {
                try {
                    connection.close ();
                } catch (GLib.Error e) {
                    // Nothing to do for a socket that is already gone
                }
            }
        }

        /* For long answers (logs, events, statistics, pulls): returns when the stream ends, or throws when cancelled.
         * An error status is thrown with the body as its message. */
        public async void stream (string method, string path, DataFunc on_data, Bytes? body = null,
                                  string? content_type = null, string[]? extra_headers = null,
                                  Cancellable? cancellable = null) throws GLib.Error {
            var connection = open_connection (cancellable);
            try {
                var input = send (connection, build_request (method, path, body, content_type, extra_headers,
                                                                   false), cancellable);
                var response = yield read_head (input, cancellable);
                if (response.status >= 400) {
                    var collected = new ByteArray ();
                    yield read_body (input, response, (chunk) => { collected.append (chunk.get_data ()); },
                                     cancellable);
                    response.body = ByteArray.free_to_bytes ((owned) collected);
                    throw error_for (response);
                }
                yield read_body (input, response, on_data, cancellable);
            } finally {
                try {
                    connection.close ();
                } catch (GLib.Error e) {
                    // Nothing to do for a socket that is already gone
                }
            }
        }

        /* A session that goes on as raw bytes (an exec's terminal). The caller closes the connection. */
        public async Upgraded upgrade (string method, string path, Bytes? body = null, string? content_type = null,
                                       Cancellable? cancellable = null) throws GLib.Error {
            var connection = open_connection (cancellable);
            try {
                var input = send (connection, build_request (method, path, body, content_type, null, true),
                                        cancellable);
                var response = yield read_head (input, cancellable);
                if (response.status >= 400) {
                    var collected = new ByteArray ();
                    yield read_body (input, response, (chunk) => { collected.append (chunk.get_data ()); },
                                     cancellable);
                    response.body = ByteArray.free_to_bytes ((owned) collected);
                    throw error_for (response);
                }
                return new Upgraded () { connection = connection, input = input };
            } catch (GLib.Error e) {
                try {
                    connection.close ();
                } catch (GLib.Error ignored) {
                    // Already gone
                }
                throw e;
            }
        }

        /* The service's own message ({"message": "..."}) when it gave one */
        public static GLib.Error error_for (Response response) {
            var message = "";
            try {
                var node = response.json ();
                if (node != null && node.get_node_type () == Json.NodeType.OBJECT) {
                    message = node.get_object ().get_string_member_with_default ("message", "");
                }
            } catch (GLib.Error e) {
                message = response.text ();
            }
            if (message == "") {
                message = "HTTP %u".printf (response.status);
            }
            switch (response.status) {
                case 404:
                    return new ApiError.NOT_FOUND ("%s", message);
                case 409:
                    return new ApiError.CONFLICT ("%s", message);
                default:
                    return new ApiError.FAILED ("%s", message);
            }
        }
    }

    /* Splits a byte stream into lines (events, statistics and pull progress arrive as one JSON object per line) */
    public class LineSplitter : Object {
        private StringBuilder pending = new StringBuilder ();

        public delegate void LineFunc (string line);

        public void push (Bytes chunk, LineFunc on_line) {
            var copy = new uint8[chunk.length + 1];
            Memory.copy (copy, chunk.get_data (), chunk.length);
            pending.append ((string) copy);
            while (true) {
                var newline = pending.str.index_of_char ('\n');
                if (newline < 0) {
                    return;
                }
                var line = pending.str.substring (0, newline);
                pending.erase (0, newline + 1);
                if (line.strip () != "") {
                    on_line (line);
                }
            }
        }
    }
}
