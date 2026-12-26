/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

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

const string BASE = "/v5.0.0/libpod";

void test_model_parsing () {
    var volume = Podman.Volume.from_json (Podman.Jx.parse_object (
        """{"Name":"data","Mountpoint":"/v/data","CreatedAt":"2026-12-17T03:13:30Z","Anonymous":true,"MountCount":2}"""));
    assert_cmpstr (volume.name, CompareOperator.EQ, "data");
    assert_cmpstr (volume.driver, CompareOperator.EQ, "local");
    assert_true (volume.anonymous);
    assert_cmpint (volume.mounts, CompareOperator.EQ, 2);
    assert_true (volume.size == -1);
    assert_true (volume.created == new DateTime.utc (2026, 12, 17, 3, 13, 30).to_unix ());

    var network = Podman.Network.from_json (Podman.Jx.parse_object (
        """{"name":"podman","id":"n1","driver":"bridge","internal":false,"dns_enabled":true,
            "subnets":[{"subnet":"10.88.0.0/16"},{"subnet":"fd00::/64"}]}"""));
    assert_true (network.is_default);
    assert_true (network.dns_enabled);
    assert_false (network.internal);
    assert_cmpstr (string.joinv (",", network.subnets), CompareOperator.EQ, "10.88.0.0/16,fd00::/64");
    assert_true (network.created == 0);

    var pod = Podman.Pod.from_json (Podman.Jx.parse_object (
        """{"Id":"p1","Name":"shop","Status":"Running","Containers":[{"Id":"a"},{"Id":"b"}]}"""));
    assert_true (pod.running);
    assert_cmpstr (string.joinv (",", pod.container_ids), CompareOperator.EQ, "a,b");

    var official = Podman.SearchResult.from_json (Podman.Jx.parse_object (
        """{"Name":"docker.io/library/nginx","Stars":20,"Official":"[OK]","Description":"web"}"""));
    assert_true (official.official);
    assert_cmpint (official.stars, CompareOperator.EQ, 20);
    assert_false (Podman.SearchResult.from_json (Podman.Jx.parse_object ("""{"Name":"x","Official":""}""")).official);

    var untagged = Podman.Image.from_json (Podman.Jx.parse_object (
        """{"Id":"0123456789abcdef","RepoTags":null,"Dangling":true,"Containers":1}"""));
    assert_cmpstr (untagged.title, CompareOperator.EQ, "<none> (0123456789ab)");
    assert_true (untagged.dangling);
}

void test_aspire_and_health () {
    var container = Podman.Container.from_json (Podman.Jx.parse_object (
        """{"Id":"abcdefabcdefabcdef","State":"paused","Status":"Up (unhealthy)",
            "Networks":["podman","aspire-persistent-network-6ec612eb-Mojo"],
            "Labels":{"com.microsoft.developer.usvc-dev.creatorProcessId":"42",
                      "com.microsoft.developer.usvc-dev.persistent":"true"}}"""));
    assert_cmpstr (container.name, CompareOperator.EQ, "abcdefabcdef");
    assert_true (container.paused);
    assert_true (container.is_aspire);
    assert_true (container.aspire_persistent);
    assert_cmpstr (container.aspire_run, CompareOperator.EQ, "42");
    assert_cmpstr (container.aspire_app, CompareOperator.EQ, "Mojo");
    assert_true (container.health == Podman.Health.UNHEALTHY);
    assert_null (container.compose_project);
    container.status = "Up (health: starting)";
    assert_true (container.health == Podman.Health.STARTING);
    container.status = "Up";
    assert_true (container.health == Podman.Health.NONE);
    var plain = new Podman.Container ();
    assert_false (plain.is_aspire);
    assert_cmpstr (plain.aspire_app, CompareOperator.EQ, "");
    assert_null (Podman.Jx.parse_object ("[1]"));
    assert_null (Podman.Jx.parse_object ("{"));
}

void test_socket_path () {
    var before = Environment.get_variable ("CONTAINERS_PODMAN_SOCKET");
    Environment.set_variable ("CONTAINERS_PODMAN_SOCKET", "/somewhere/else.sock", true);
    assert_cmpstr (new Podman.Client ().http.socket_path, CompareOperator.EQ, "/somewhere/else.sock");
    Environment.unset_variable ("CONTAINERS_PODMAN_SOCKET");
    assert_true (Podman.Http.default_socket_path ().has_suffix ("/podman/podman.sock"));
    if (before != null) {
        Environment.set_variable ("CONTAINERS_PODMAN_SOCKET", before, true);
    }
}

async void check_changes (Podman.Client client, FakeServer server) throws GLib.Error {
    server.accept_changes = true;
    server.answers["GET " + BASE + "/containers/web/json"] = FakeServer.ok_json ("{\"Id\":\"web-id\"}");
    assert_cmpstr ((yield client.inspect_container ("web")).get_string_member ("Id"), CompareOperator.EQ, "web-id");

    server.answers["POST " + BASE + "/containers/prune"] = FakeServer.ok_json ("[{\"Id\":\"a\"},{\"Id\":\"b\"}]");
    assert_cmpint (yield client.prune_containers (), CompareOperator.EQ, 2);

    yield client.container_action ("web", "stop");
    assert_cmpint (server.count ("POST " + BASE + "/containers/web/stop?timeout=10"), CompareOperator.EQ, 1);
    yield client.rename_container ("web", "new name");
    assert_cmpint (server.count ("POST " + BASE + "/containers/web/rename?name=new%20name"), CompareOperator.EQ, 1);
    yield client.remove_image ("sha256:1", true);
    assert_cmpint (server.count ("DELETE " + BASE + "/images/sha256%3A1?force=true"), CompareOperator.EQ, 1);
    yield client.tag_image ("img", "localhost/app", "v1");
    assert_cmpint (server.count ("POST " + BASE + "/images/img/tag?repo=localhost%2Fapp&tag=v1"), CompareOperator.EQ, 1);
    yield client.prune_images (true);
    assert_cmpint (server.count ("POST " + BASE + "/images/prune?all=true"), CompareOperator.EQ, 1);
    yield client.create_volume ("say \"hi\"");
    assert_cmpstr (server.body_of ("POST " + BASE + "/volumes/create"), CompareOperator.EQ, "{\"Name\":\"say \\\"hi\\\"\"}");
    yield client.remove_volume ("data");
    assert_cmpint (server.count ("DELETE " + BASE + "/volumes/data?force=false"), CompareOperator.EQ, 1);
    yield client.prune_volumes ();
    assert_cmpint (server.count ("POST " + BASE + "/volumes/prune"), CompareOperator.EQ, 1);
    yield client.create_network ("backend");
    assert_cmpstr (server.body_of ("POST " + BASE + "/networks/create"), CompareOperator.EQ,
                   "{\"name\":\"backend\",\"dns_enabled\":true}");
    yield client.remove_network ("backend", true);
    assert_cmpint (server.count ("DELETE " + BASE + "/networks/backend?force=true"), CompareOperator.EQ, 1);
    yield client.prune_networks ();
    assert_cmpint (server.count ("POST " + BASE + "/networks/prune"), CompareOperator.EQ, 1);
    yield client.pod_action ("p1", "restart");
    assert_cmpint (server.count ("POST " + BASE + "/pods/p1/restart"), CompareOperator.EQ, 1);
    yield client.remove_pod ("p1");
    assert_cmpint (server.count ("DELETE " + BASE + "/pods/p1?force=true"), CompareOperator.EQ, 1);

    server.answers["GET " + BASE + "/containers/web/archive?path=%2Fetc"] = FakeServer.ok_json ("tar-bytes");
    assert_cmpstr (text_of (yield client.archive ("web", "/etc")), CompareOperator.EQ, "tar-bytes");
    yield client.put_archive ("web", "/tmp", new Bytes ("new-tar".data));
    assert_cmpstr (server.body_of ("PUT " + BASE + "/containers/web/archive?path=%2Ftmp"), CompareOperator.EQ, "new-tar");

    server.answers["POST " + BASE + "/play/kube?start=false&replace=true"] =
        FakeServer.ok_json ("{\"Pods\":[{\"ID\":\"one\"},{\"ID\":\"two\"}]}");
    var made = yield client.play_kube (new Bytes ("kind: Pod".data), false, true);
    assert_cmpstr (string.joinv (",", made), CompareOperator.EQ, "one,two");
    yield client.down_kube (new Bytes ("kind: Pod".data));
    assert_cmpstr (server.body_of ("DELETE " + BASE + "/play/kube"), CompareOperator.EQ, "kind: Pod");
}

async void check_lists (Podman.Client client, FakeServer server) throws GLib.Error {
    server.answers["GET " + BASE + "/volumes/json"] = FakeServer.ok_json ("[{\"Name\":\"a\"},{\"Name\":\"b\"}]");
    server.answers["GET " + BASE + "/system/df"] = FakeServer.ok_json ("{\"Volumes\":[{\"VolumeName\":\"b\",\"Size\":512}]}");
    var volumes = yield client.volumes ();
    yield client.fill_volume_sizes (volumes);
    assert_true (volumes[0].size == -1);
    assert_true (volumes[1].size == 512);

    server.answers["GET " + BASE + "/networks/json"] = FakeServer.ok_json ("[{\"name\":\"backend\"}]");
    assert_cmpstr ((yield client.networks ())[0].name, CompareOperator.EQ, "backend");
    server.answers["GET " + BASE + "/pods/json"] = FakeServer.ok_json ("[{\"Name\":\"shop\"}]");
    assert_cmpstr ((yield client.pods ())[0].name, CompareOperator.EQ, "shop");
    server.answers["GET " + BASE + "/images/search?term=web%20server&limit=25"] = FakeServer.ok_json ("[{\"Name\":\"nginx\"}]");
    assert_cmpstr ((yield client.search_images ("web server"))[0].name, CompareOperator.EQ, "nginx");

    server.answers["GET " + BASE + "/containers/stats?stream=false&containers=a&containers=b"] =
        FakeServer.ok_json ("{\"Stats\":[{\"ContainerID\":\"b\",\"PIDs\":9}]}");
    var samples = yield client.stats_once ({ "a", "b" });
    assert_cmpuint (samples.size (), CompareOperator.EQ, 1);
    assert_true (samples["b"].pids == 9);
    assert_cmpuint ((yield client.stats_once ({})).size (), CompareOperator.EQ, 0);

    // A terminal's log is plain bytes, passed on as they are
    server.answers["GET " + BASE + "/containers/web/logs?stdout=true&stderr=true&follow=false&tail=all&timestamps=true"] =
        FakeServer.ok_json ("plain text");
    var output = new StringBuilder ();
    yield client.logs ("web", false, -1, true, true, (stream, payload) => { output.append (text_of (payload)); });
    assert_cmpstr (output.str, CompareOperator.EQ, "plain text");

    // A chunk may carry an extension and the last one trailers
    server.answers["GET " + BASE + "/containers/json?all=true"] =
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2;name=x\r\n[]\r\n0\r\nX-Trailer: 1\r\n\r\n";
    assert_cmpuint ((yield client.containers ()).length, CompareOperator.EQ, 0);

    server.answers["POST " + BASE + "/images/pull?reference=ghcr.io%2Fme%2Fapp"] =
        "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nnot json\n{\"stream\":\"done\\n\"}\n";
    var progress = new StringBuilder ();
    yield client.pull_image ("ghcr.io/me/app", (line) => { progress.append (line); }, "c2VjcmV0");
    assert_cmpstr (progress.str, CompareOperator.EQ, "done");
    assert_true ("X-Registry-Auth: c2VjcmV0\n" in server.last_headers);
}

async string failure_of (Podman.Client client, FakeServer server, string answer) {
    server.answers["GET " + BASE + "/pods/json"] = answer;
    try {
        yield client.pods ();
    } catch (Podman.ApiError.CONFLICT e) {
        return "conflict:" + e.message;
    } catch (Podman.ApiError.FAILED e) {
        return "failed:" + e.message;
    } catch (Podman.ApiError.PROTOCOL e) {
        return "protocol:" + e.message;
    } catch (GLib.Error e) {
        return "other:" + e.message;
    }
    return "none";
}

async void check_errors (Podman.Client client, FakeServer server) throws GLib.Error {
    assert_cmpstr (yield failure_of (client, server,
        "HTTP/1.1 409 Conflict\r\nContent-Length: 19\r\n\r\n{\"message\":\"busy\"}\n"), CompareOperator.EQ, "conflict:busy");
    assert_cmpstr (yield failure_of (client, server, "HTTP/1.1 500 Oops\r\nContent-Length: 0\r\n\r\n"),
                   CompareOperator.EQ, "failed:HTTP 500");
    assert_cmpstr (yield failure_of (client, server, "HTTP/1.1 500 Oops\r\nContent-Length: 6\r\n\r\nbroken"),
                   CompareOperator.EQ, "failed:broken");
    assert_cmpstr (yield failure_of (client, server, "SSH-2.0-nothing\r\n\r\n"), CompareOperator.EQ,
                   "protocol:Not an HTTP answer");
    assert_cmpstr (yield failure_of (client, server, ""), CompareOperator.EQ, "protocol:The service closed the connection");

    // An error status on a long answer or an upgrade is thrown too
    try {
        yield client.events ((type, action, name) => { assert_not_reached (); });
        assert_not_reached ();
    } catch (Podman.ApiError.FAILED e) {
        assert_cmpstr (e.message, CompareOperator.EQ, "no events");
    }
    try {
        yield client.exec_start ("gone");
        assert_not_reached ();
    } catch (Podman.ApiError.NOT_FOUND e) {
        assert_cmpstr (e.message, CompareOperator.EQ, "no such container");
    }
}

uint8[] frame (uint8 stream, string text) {
    var bytes = new ByteArray ();
    bytes.append ({ stream, 0, 0, 0, 0, 0, 0, (uint8) text.length });
    bytes.append (text.data);
    return bytes.data[0:bytes.len];
}

/* The stand-in accepts in this main loop, so the wait for the child has to run it */
void talk (Subprocess process, Bytes? input, out Bytes output, out Bytes errors) {
    var loop = new MainLoop ();
    Bytes? got = null;
    Bytes? failed = null;
    process.communicate_async.begin (input, null, (obj, res) => {
        try {
            process.communicate_async.end (res, out got, out failed);
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
        loop.quit ();
    });
    loop.run ();
    output = got;
    errors = failed;
}

/* The console's relay as the terminal runs it, but on pipes: this program started again with --exec-bridge */
void test_exec_bridge () {
    var answer = new ByteArray ();
    answer.append ("HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\n".data);
    answer.append (frame (1, "out\n"));
    answer.append (frame (2, "err\n"));
    server.answers.set_bytes ("POST " + BASE + "/exec/exec1/start", ByteArray.free_to_bytes ((owned) answer));
    try {
        var launcher = new SubprocessLauncher (SubprocessFlags.STDIN_PIPE | SubprocessFlags.STDOUT_PIPE |
                                               SubprocessFlags.STDERR_PIPE);
        launcher.setenv ("CONTAINERS_PODMAN_SOCKET", server.path, true);
        var process = launcher.spawnv ({ self, "--exec-bridge", "web", "cat" });
        // The stand-in echoes what is piped in, so a frame sent there comes back as output
        Bytes output, errors;
        talk (process, new Bytes (frame (1, "typed")), out output, out errors);
        assert_cmpstr (text_of (output), CompareOperator.EQ, "out\ntyped");
        assert_cmpstr (text_of (errors), CompareOperator.EQ, "err\n");
        assert_cmpint (process.get_exit_status (), CompareOperator.EQ, 3);
        var body = server.body_of ("POST " + BASE + "/containers/web/exec");
        assert_true ("\"Tty\":false" in body);
        assert_true ("\"Cmd\":[\"cat\"]" in body);

        launcher.setenv ("CONTAINERS_PODMAN_SOCKET", server.path + ".missing", true);
        process = launcher.spawnv ({ self, "--exec-bridge", "web", "cat" });
        talk (process, new Bytes (new uint8[0]), out output, out errors);
        assert_cmpint (process.get_exit_status (), CompareOperator.EQ, 125);
        assert_cmpuint ((uint) errors.length, CompareOperator.GT, 0);
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
}

delegate void AsyncStart (Podman.Client client, FakeServer server, AsyncReadyCallback done);

string self;

void run_async (owned AsyncStart start, owned AsyncEnd end) {
    var loop = new MainLoop ();
    start (new Podman.Client (new Podman.Http (server.path)), server, (obj, res) => {
        try {
            end (res);
            finish (loop, null);
        } catch (GLib.Error e) {
            finish (loop, e);
        }
    });
    loop.run ();
}

delegate void AsyncEnd (AsyncResult res) throws GLib.Error;

/* The server of the running case */
FakeServer server;

/* A case with a stand-in Podman of its own, shut down afterwards */
class Fixture {
    private TestFunc body;
    private bool ready = false;

    public Fixture (owned TestFunc body) {
        this.body = (owned) body;
    }

    public void set_up () {
        server = make_server ();
        ready = true;
    }

    public void run () {
        body ();
    }

    /* GLib also calls this when it frees a case that never ran */
    public void tear_down () {
        if (ready) {
            ready = false;
            server.shut_down ();
            server = null;
        }
    }
}

GenericArray<Fixture> fixtures;

void add (TestSuite suite, string name, owned TestFunc body) {
    var fixture = new Fixture ((owned) body);
    fixtures.add (fixture);
    suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
}

int main (string[] args) {
    if (args.length > 2 && args[1] == "--exec-bridge") {
        return Podman.ExecBridge.run_blocking (args[2], args[3:args.length]);
    }
    self = args[0];
    Test.init (ref args);
    Test.add_func ("/models/parse", test_model_parsing);
    Test.add_func ("/models/aspire-health", test_aspire_and_health);
    Test.add_func ("/http/socket-path", test_socket_path);
    fixtures = new GenericArray<Fixture> ();
    var exec_suite = new TestSuite ("exec");
    add (exec_suite, "bridge", test_exec_bridge);
    TestSuite.get_root ().add_suite ((owned) exec_suite);
    var client = new TestSuite ("client");
    add (client, "changes", () => {
        run_async ((c, s, done) => { check_changes.begin (c, s, done); }, (res) => { check_changes.end (res); });
    });
    add (client, "lists", () => {
        run_async ((c, s, done) => { check_lists.begin (c, s, done); }, (res) => { check_lists.end (res); });
    });
    add (client, "errors", () => {
        run_async ((c, s, done) => {
            s.answers["GET " + BASE + "/events?stream=true"] =
                "HTTP/1.1 500 Oops\r\nContent-Length: 23\r\n\r\n{\"message\":\"no events\"}";
            check_errors.begin (c, s, done);
        }, (res) => { check_errors.end (res); });
    });
    add (client, "calls", () => {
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
    add (client, "streams", () => {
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
    add (client, "exec", () => {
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
    add (client, "unavailable", () => {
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
    TestSuite.get_root ().add_suite ((owned) client);
    Test.add_func ("/frames", test_frames);
    Test.add_func ("/lines", test_lines);
    Test.add_func ("/ports", test_ports);
    Test.add_func ("/containers/parse", test_container_parsing);
    Test.add_func ("/stats/parse", test_stats_parsing);
    return Test.run ();
}
