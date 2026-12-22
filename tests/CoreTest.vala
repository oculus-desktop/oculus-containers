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
    private string dir;
    private ThreadedSocketService service = new ThreadedSocketService (10);
    public Answers answers = new Answers ();
    public Mutex lock_ = Mutex ();
    public GenericArray<string> seen = new GenericArray<string> ();

    public FakeServer () throws GLib.Error {
        dir = DirUtils.make_tmp ("containers-test-XXXXXX");
        path = Path.build_filename (dir, "podman.sock");
        service.add_address (new UnixSocketAddress (path), SocketType.STREAM, SocketProtocol.DEFAULT, null, null);
        service.run.connect (on_incoming);
        service.start ();
    }

    ~FakeServer () {
        service.stop ();
        FileUtils.remove (path);
        DirUtils.remove (dir);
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
            while (true) {
                var line = input.read_line (out length);
                if (line == null || line == "") {
                    break;
                }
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
            seen.add (request_line + "\n" + body);
            var answer = answers.get (request_line.split (" HTTP/")[0]);
            lock_.unlock ();
            if (answer == null) {
                answer = new Bytes (("HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: 31\r\n\r\n" +
                                     "{\"message\":\"no such container\"}").data);
            }
            var upgrade = ((string) Bytes.unref_to_data (new Bytes (answer.get_data ()[0:12]))).has_prefix ("HTTP/1.1 101");
            if (upgrade) {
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

void finish (MainLoop loop, GLib.Error? failure) {
    if (failure != null) {
        Test.message ("%s", failure.message);
        Test.fail ();
    }
    loop.quit ();
}

void test_frames () {
    var decoder = new Podman.FrameDecoder ();
    var seen = new StringBuilder ();
    // Two frames, the second split across three pushes, with a header cut in half
    uint8[] all = {
        1, 0, 0, 0, 0, 0, 0, 5, 'h', 'e', 'l', 'l', 'o',
        2, 0, 0, 0, 0, 0, 0, 3, 'e', 'r', 'r'
    };
    decoder.push (new Bytes (all[0:10]), (s, p) => { seen.append_printf ("%u:%s;", s, text_of (p)); });
    decoder.push (new Bytes (all[10:17]), (s, p) => { seen.append_printf ("%u:%s;", s, text_of (p)); });
    decoder.push (new Bytes (all[17:24]), (s, p) => { seen.append_printf ("%u:%s;", s, text_of (p)); });
    assert_cmpstr (seen.str, CompareOperator.EQ, "1:hello;2:err;");
}

void test_lines () {
    var splitter = new Podman.LineSplitter ();
    var lines = new GenericArray<string> ();
    splitter.push (new Bytes ("{\"a\":1}\n{\"b\"".data), (l) => { lines.add (l); });
    splitter.push (new Bytes (":2}\n\n{\"c\":3}\n".data), (l) => { lines.add (l); });
    assert_cmpuint (lines.length, CompareOperator.EQ, 3);
    assert_cmpstr (lines[1], CompareOperator.EQ, "{\"b\":2}");
}

void test_ports () {
    var port = new Podman.Port () { host_port = 8080, container_port = 80, host_ip = "" };
    assert_cmpstr (port.to_label (), CompareOperator.EQ, "8080→80");
    assert_true (port.is_web_reachable ());
    var range = new Podman.Port () { host_port = 8000, container_port = 9000, range = 10, protocol = "udp" };
    assert_cmpstr (range.to_label (), CompareOperator.EQ, "8000-8009→9000-9009/udp");
    assert_false (range.is_web_reachable ());
    var other = new Podman.Port () { host_port = 80, container_port = 80, host_ip = "10.0.0.5" };
    assert_false (other.is_web_reachable ());
}

void test_container_parsing () {
    var json = """{"Id":"e9f4346c3401a5a1e2d72b596203d47d88b06f94fbc0c9c33209538b44760e9c","Names":["web"],
        "Image":"nginx:1.27","State":"running","Status":"Up 3 hours (healthy)","ExitCode":0,
        "Created":"2026-12-17T03:13:30.426278178Z","IsInfra":false,"Pod":"","PodName":"",
        "Labels":{"com.docker.compose.project":"shop"},
        "Ports":[{"host_ip":"","container_port":80,"host_port":8080,"range":1,"protocol":"tcp"}]}""";
    var container = Podman.Container.from_json (Podman.Jx.parse_object (json));
    assert_cmpstr (container.name, CompareOperator.EQ, "web");
    assert_true (container.running);
    assert_true (container.health == Podman.Health.HEALTHY);
    assert_cmpstr (container.compose_project, CompareOperator.EQ, "shop");
    assert_cmpuint (container.ports.length, CompareOperator.EQ, 1);
    assert_cmpstr (container.short_id, CompareOperator.EQ, "e9f4346c3401");
    assert_cmpint ((int) container.created, CompareOperator.GT, 0);

    var failed = Podman.Container.from_json (Podman.Jx.parse_object (
        """{"Id":"abc","Names":["worker"],"State":"exited","Status":"Exited (1) 2 minutes ago","ExitCode":1}"""));
    assert_true (failed.failed);
    assert_false (failed.running);
}

void test_stats_parsing () {
    var sample = Podman.Sample.from_json (Podman.Jx.parse_object (
        """{"CPU":12.5,"MemUsage":1000,"MemLimit":4000,"PIDs":3,"BlockInput":7,"BlockOutput":9,
            "Network":{"eth0":{"RxBytes":10,"TxBytes":20},"eth1":{"RxBytes":1,"TxBytes":2}}}"""));
    assert_cmpfloat_with_epsilon (sample.cpu_percent, 12.5, 0.001);
    assert_cmpint ((int) sample.net_in, CompareOperator.EQ, 11);
    assert_cmpint ((int) sample.net_out, CompareOperator.EQ, 22);
    assert_cmpint ((int) sample.block_out, CompareOperator.EQ, 9);
}

async void check_client (Podman.Client client, FakeServer server) throws GLib.Error {
    var containers = yield client.containers ();
    assert_cmpuint (containers.length, CompareOperator.EQ, 2);
    assert_cmpstr (containers[0].name, CompareOperator.EQ, "web");

    var info = yield client.info ();
    assert_cmpstr (info.version, CompareOperator.EQ, "6.2.1");
    assert_true (info.rootless);

    // Chunked answer, split in the middle of the JSON
    var images = yield client.images ();
    assert_cmpuint (images.length, CompareOperator.EQ, 1);
    assert_cmpstr (images[0].title, CompareOperator.EQ, "docker.io/library/nginx:1.27");

    // A missing container is NOT_FOUND with the service's message
    try {
        yield client.container_action ("nope", "start");
        assert_not_reached ();
    } catch (Podman.ApiError.NOT_FOUND e) {
        assert_cmpstr (e.message, CompareOperator.EQ, "no such container");
    }

    // An already-started container (304) is not an error
    yield client.container_action ("web", "start");

    // Names are escaped in the path
    yield client.remove_container ("a b", true);
    server.lock_.lock ();
    var last = server.seen[server.seen.length - 1];
    server.lock_.unlock ();
    assert_true (last.has_prefix ("DELETE /v5.0.0/libpod/containers/a%20b?force=true&v=false"));
}

async void check_streams (Podman.Client client, FakeServer server) throws GLib.Error {
    var output = new StringBuilder ();
    yield client.logs ("web", false, 100, false, false, (stream, payload) => {
        output.append_printf ("%u:%s", stream, text_of (payload));
    });
    assert_cmpstr (output.str, CompareOperator.EQ, "1:one\n2:two\n");

    var samples = 0;
    yield client.stats ("web", (sample) => { samples++; assert_cmpint ((int) sample.pids, CompareOperator.EQ, 4); });
    assert_cmpint (samples, CompareOperator.EQ, 2);

    var events = new GenericArray<string> ();
    yield client.events ((type, action, name) => { events.add ("%s/%s/%s".printf (type, action, name)); });
    assert_cmpuint (events.length, CompareOperator.EQ, 1);
    assert_cmpstr (events[0], CompareOperator.EQ, "container/start/web");

    var progress = new GenericArray<string> ();
    try {
        yield client.pull_image ("docker.io/library/nope", (line) => { progress.add (line); });
        assert_not_reached ();
    } catch (Podman.ApiError.FAILED e) {
        assert_cmpstr (e.message, CompareOperator.EQ, "manifest unknown");
    }
    assert_cmpuint (progress.length, CompareOperator.EQ, 1);
}

async void check_exec (Podman.Client client, FakeServer server) throws GLib.Error {
    var exec_id = yield client.exec_create ("web", { "/bin/sh" });
    assert_cmpstr (exec_id, CompareOperator.EQ, "exec1");
    var session = yield client.exec_start (exec_id);
    yield session.write (new Bytes ("ping".data));
    // The server first says hello with the upgrade answer's tail, then echoes
    var hello = yield session.input.read_some (5);
    assert_cmpstr (text_of (hello), CompareOperator.EQ, "hello");
    var echo = yield session.input.read_some (4);
    assert_cmpstr (text_of (echo), CompareOperator.EQ, "ping");
    session.connection.close ();
    yield client.exec_resize (exec_id, 80, 24);
    var code = yield client.exec_exit_code (exec_id);
    assert_cmpint (code, CompareOperator.EQ, 3);
}

async void check_unavailable (Podman.Client client, FakeServer server) throws GLib.Error {
    try {
        yield client.containers ();
        assert_not_reached ();
    } catch (Podman.ApiError.UNAVAILABLE e) {
        // Podman is not running for this person
    }
}

FakeServer make_server () {
    try {
        var server = new FakeServer ();
        var base_ = "/v5.0.0/libpod";
        server.answers["GET " + base_ + "/containers/json?all=true"] = FakeServer.ok_json (
            """[{"Id":"aaaaaaaaaaaaaaaa","Names":["web"],"Image":"nginx","State":"running","Status":"Up 1 hour"},
                {"Id":"bbbbbbbbbbbbbbbb","Names":["db"],"Image":"postgres","State":"exited","Status":"Exited (0)"}]""");
        server.answers["GET " + base_ + "/info"] = FakeServer.ok_json (
            """{"host":{"cpus":4,"memTotal":1000,"os":"linux","security":{"rootless":true}},"version":{"Version":"6.2.1"}}""");
        var image = "[{\"Id\":\"cc\",\"RepoTags\":[\"docker.io/library/nginx:1.27\"],\"Size\":10,\"Created\":1}]";
        server.answers["GET " + base_ + "/images/json"] =
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n%x\r\n%s\r\n%x\r\n%s\r\n0\r\n\r\n".printf (
                20, image.substring (0, 20), image.length - 20, image.substring (20));
        server.answers["POST " + base_ + "/containers/web/start"] = "HTTP/1.1 304 Not Modified\r\n\r\n";
        server.answers["DELETE " + base_ + "/containers/a%20b?force=true&v=false"] = "HTTP/1.1 204 No Content\r\n\r\n";
        var log = new ByteArray ();
        log.append ("HTTP/1.1 200 OK\r\nContent-Length: 24\r\n\r\n".data);
        log.append ({ 1, 0, 0, 0, 0, 0, 0, 4, 'o', 'n', 'e', '\n', 2, 0, 0, 0, 0, 0, 0, 4, 't', 'w', 'o', '\n' });
        server.answers.set_bytes ("GET " + base_ + "/containers/web/logs?stdout=true&stderr=true&follow=false&tail=100&timestamps=false",
                                  ByteArray.free_to_bytes ((owned) log));
        var stats = "{\"Stats\":[{\"PIDs\":4}]}\n{\"Stats\":[{\"PIDs\":4}]}\n";
        server.answers["GET " + base_ + "/containers/stats?containers=web&stream=true"] =
            "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" + stats;
        server.answers["GET " + base_ + "/events?stream=true"] =
            "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"Type\":\"container\",\"Action\":\"start\",\"Actor\":{\"Attributes\":{\"name\":\"web\"}}}\n";
        server.answers["POST " + base_ + "/images/pull?reference=docker.io%2Flibrary%2Fnope"] =
            "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n{\"stream\":\"Trying to pull docker.io/library/nope\\n\"}\n{\"error\":\"manifest unknown\"}\n";
        server.answers["POST " + base_ + "/containers/web/exec"] = FakeServer.ok_json ("{\"Id\":\"exec1\"}");
        server.answers["POST " + base_ + "/exec/exec1/start"] =
            "HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\nhello";
        server.answers["POST " + base_ + "/exec/exec1/resize?w=80&h=24"] = "HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n";
        server.answers["GET " + base_ + "/exec/exec1/json"] = FakeServer.ok_json ("{\"ExitCode\":3}");
        return server;
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

int main (string[] args) {
    Test.init (ref args);
    Test.add_func ("/frames", test_frames);
    Test.add_func ("/lines", test_lines);
    Test.add_func ("/ports", test_ports);
    Test.add_func ("/containers/parse", test_container_parsing);
    Test.add_func ("/stats/parse", test_stats_parsing);
    Test.add_func ("/client/calls", () => {
        var server = make_server ();
        var loop = new MainLoop ();
        check_client.begin (new Podman.Client (new Podman.Http (server.path)), server, (obj, res) => {
            try {
                check_client.end (res);
                finish (loop, null);
            } catch (GLib.Error e) {
                finish (loop, e);
            }
        });
        loop.run ();
    });
    Test.add_func ("/client/streams", () => {
        var server = make_server ();
        var loop = new MainLoop ();
        check_streams.begin (new Podman.Client (new Podman.Http (server.path)), server, (obj, res) => {
            try {
                check_streams.end (res);
                finish (loop, null);
            } catch (GLib.Error e) {
                finish (loop, e);
            }
        });
        loop.run ();
    });
    Test.add_func ("/client/exec", () => {
        var server = make_server ();
        var loop = new MainLoop ();
        check_exec.begin (new Podman.Client (new Podman.Http (server.path)), server, (obj, res) => {
            try {
                check_exec.end (res);
                finish (loop, null);
            } catch (GLib.Error e) {
                finish (loop, e);
            }
        });
        loop.run ();
    });
    Test.add_func ("/client/unavailable", () => {
        var server = make_server ();
        var loop = new MainLoop ();
        check_unavailable.begin (new Podman.Client (new Podman.Http (server.path + ".missing")), server, (obj, res) => {
            try {
                check_unavailable.end (res);
                finish (loop, null);
            } catch (GLib.Error e) {
                finish (loop, e);
            }
        });
        loop.run ();
    });
    return Test.run ();
}
