/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Canned answers by request line ("GET /path"), kept as bytes because frames hold NUL */
class Answers : Object {
    private HashTable<string, Bytes> table = new HashTable<string, Bytes> (str_hash, str_equal);

    public new void set (string key, string value) {
        table[key] = new Bytes (value.data);
    }

    public void set_bytes (string key, Bytes value) {
        table[key] = value;
    }

    public new Bytes? get (string key) {
        return table[key];
    }
}

/* A libpod stand-in on a real Unix socket. Each request line maps to a canned answer. */
class FakeServer : Object {
    public string path;
    private string? dir = null;
    private bool stopped = false;
    private ThreadedSocketService service = new ThreadedSocketService (32);
    public Answers answers = new Answers ();
    public Mutex lock_ = Mutex ();
    public GenericArray<string> seen = new GenericArray<string> ();
    /* Answers to these stay open, as the event and statistics streams do, until the client hangs up */
    public GenericSet<string> held = new GenericSet<string> (str_hash, str_equal);
    private HashTable<string, SocketConnection> open_streams = new HashTable<string, SocketConnection> (str_hash, str_equal);
    /* Answer "204 No Content" to a change nobody gave an answer for */
    public bool accept_changes = false;
    private GenericArray<SocketConnection> sessions = new GenericArray<SocketConnection> ();
    /* The header lines of the last request */
    public string last_headers = "";

    public FakeServer (string? socket_path = null) throws GLib.Error {
        if (socket_path == null) {
            dir = DirUtils.make_tmp ("containers-test-XXXXXX");
            path = Path.build_filename (dir, "podman.sock");
        } else {
            path = socket_path;
            FileUtils.remove (path);
        }
        service.add_address (new UnixSocketAddress (path), SocketType.STREAM, SocketProtocol.DEFAULT, null, null);
        service.run.connect (on_incoming);
        service.start ();
    }

    ~FakeServer () {
        shut_down ();
    }

    /* Goes away, as a stopped Podman does: open streams end and the socket disappears */
    public void shut_down () {
        if (stopped) {
            // Another server may be at the same path by now
            return;
        }
        stopped = true;
        service.stop ();
        service.close ();
        lock_.lock ();
        open_streams.foreach ((key, connection) => {
            try {
                connection.socket.shutdown (true, true);
            } catch (GLib.Error e) {
                // Already closed
            }
        });
        lock_.unlock ();
        FileUtils.remove (path);
        if (dir != null) {
            DirUtils.remove (dir);
        }
    }

    /* Sends more on a held stream */
    public void push (string key, string data) {
        lock_.lock ();
        var connection = open_streams[key];
        lock_.unlock ();
        assert_nonnull (connection);
        try {
            connection.output_stream.write_all (data.data, null);
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
    }

    /* Ends every exec session, as Podman does when the command ends */
    public void hang_up () {
        lock_.lock ();
        for (var i = 0; i < sessions.length; i++) {
            var session = sessions[i];
            try {
                session.socket.shutdown (true, true);
            } catch (GLib.Error e) {
                // Already closed
            }
        }
        sessions.remove_range (0, sessions.length);
        lock_.unlock ();
    }

    public bool streaming (string key) {
        lock_.lock ();
        var result = open_streams.contains (key);
        lock_.unlock ();
        return result;
    }

    /* How many requests began with this request line, and the body of the last of them */
    public int count (string prefix) {
        var n = 0;
        lock_.lock ();
        foreach (var request in seen) {
            if (request.has_prefix (prefix)) {
                n++;
            }
        }
        lock_.unlock ();
        return n;
    }

    public string body_of (string prefix) {
        var result = "";
        lock_.lock ();
        foreach (var request in seen) {
            if (request.has_prefix (prefix)) {
                result = request.substring (request.index_of_char ('\n') + 1);
            }
        }
        lock_.unlock ();
        return result;
    }

    public static string ok_json (string json) {
        return "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s".printf (json.length, json);
    }

    private bool on_incoming (SocketConnection connection, Object? source) {
        try {
            var input = new DataInputStream (connection.input_stream) { newline_type = DataStreamNewlineType.CR_LF };
            size_t length;
            var request_line = input.read_line (out length);
            int content_length = 0;
            var headers = new StringBuilder ();
            while (true) {
                var line = input.read_line (out length);
                if (line == null || line == "") {
                    break;
                }
                headers.append (line).append_c ('\n');
                if (line.down ().has_prefix ("content-length:")) {
                    content_length = int.parse (line.substring (15).strip ());
                }
            }
            var body = "";
            if (content_length > 0) {
                var bytes = input.read_bytes (content_length);
                body = text_of (bytes);
            }
            lock_.lock ();
            last_headers = headers.str;
            seen.add (request_line + "\n" + body);
            var key = request_line.split (" HTTP/")[0];
            var answer = answers.get (key);
            var hold = held.contains (key);
            if (answer == null && accept_changes && !key.has_prefix ("GET ")) {
                answer = new Bytes ("HTTP/1.1 204 No Content\r\n\r\n".data);
            }
            lock_.unlock ();
            if (answer == null) {
                answer = new Bytes (("HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 31\r\n\r\n" +
                                     "{\"message\":\"no such container\"}").data);
            }
            var upgrade = answer.length >= 12 && ((string) Bytes.unref_to_data (new Bytes (answer.get_data ()[0:12]))).has_prefix ("HTTP/1.1 101");
            if (upgrade) {
                lock_.lock ();
                sessions.add (connection);
                lock_.unlock ();
                // An exec session: say hello, then echo what comes in until the client stops
                connection.output_stream.write_all (answer.get_data (), null);
                var buffer = new uint8[256];
                while (true) {
                    var n = input.read (buffer);
                    if (n <= 0) {
                        break;
                    }
                    connection.output_stream.write_all (buffer[0:n], null);
                }
            } else {
                connection.output_stream.write_all (answer.get_data (), null);
                if (hold) {
                    lock_.lock ();
                    open_streams[key] = connection;
                    lock_.unlock ();
                    var buffer = new uint8[16];
                    while (input.read (buffer) > 0) {
                    }
                }
            }
            connection.close ();
        } catch (GLib.Error e) {
            // The client went away: nothing to answer
        }
        return true;
    }
}

string text_of (Bytes bytes) {
    var copy = new uint8[bytes.length + 1];
    Memory.copy (copy, bytes.get_data (), bytes.length);
    return (string) copy;
}
