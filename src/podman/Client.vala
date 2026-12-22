/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

namespace Podman {
    /* Splits the 8-byte frames of a log or exec stream: [stream, 0, 0, 0, length (big endian)] payload */
    public class FrameDecoder : Object {
        public const uint8 STDOUT = 1;
        public const uint8 STDERR = 2;

        public delegate void FrameFunc (uint8 stream, Bytes payload);

        private ByteArray buffer = new ByteArray ();

        public void push (Bytes chunk, FrameFunc on_frame) {
            buffer.append (chunk.get_data ());
            while (buffer.len >= 8) {
                var size = ((uint) buffer.data[4] << 24) | ((uint) buffer.data[5] << 16) |
                           ((uint) buffer.data[6] << 8) | (uint) buffer.data[7];
                if (buffer.len < 8 + size) {
                    return;
                }
                var stream = buffer.data[0];
                var payload = new Bytes (buffer.data[8:8 + size]);
                buffer.remove_range (0, 8 + size);
                on_frame (stream, payload);
            }
        }
    }

    public class Client : Object {
        public const string API = "/v5.0.0/libpod";

        public Http http { get; construct; }

        public Client (Http? http = null) {
            Object (http: http ?? new Http (Http.default_socket_path ()));
        }

        public static string encode (string value) {
            return Uri.escape_string (value, null, false);
        }

        private static Bytes json_body (Json.Node node) {
            var generator = new Json.Generator () { root = node };
            return new Bytes (generator.to_data (null).data);
        }

        private async Response call (string method, string path, Bytes? body = null, string? content_type = null,
                                     string[]? headers = null, Cancellable? cancellable = null) throws GLib.Error {
            var response = yield http.request (method, API + path, body, content_type, headers, cancellable);
            if (response.status >= 400) {
                throw Http.error_for (response);
            }
            return response;
        }

        private async Json.Node? get_json (string path, Cancellable? cancellable = null) throws GLib.Error {
            var response = yield call ("GET", path, null, null, null, cancellable);
            return response.json ();
        }

        /* ---- Service ---- */

        public async SystemInfo info (Cancellable? cancellable = null) throws GLib.Error {
            var node = yield get_json ("/info", cancellable);
            var result = new SystemInfo ();
            if (node != null && node.get_node_type () == Json.NodeType.OBJECT) {
                var host = Jx.obj (node.get_object (), "host");
                var version = Jx.obj (node.get_object (), "version");
                if (version != null) {
                    result.version = Jx.str (version, "Version");
                }
                if (host != null) {
                    result.rootless = Jx.obj (host, "security") != null ?
                        Jx.flag (Jx.obj (host, "security"), "rootless", true) : true;
                    result.cpus = (int) Jx.num (host, "cpus");
                    result.memory_total = Jx.num (host, "memTotal");
                    result.os = Jx.str (host, "os");
                }
            }
            return result;
        }

        /* Sizes of images and volumes, which the list calls leave out */
        public async void fill_volume_sizes (GenericArray<Volume> volumes, Cancellable? cancellable = null) throws GLib.Error {
            var node = yield get_json ("/system/df", cancellable);
            if (node == null || node.get_node_type () != Json.NodeType.OBJECT) {
                return;
            }
            var list = Jx.arr (node.get_object (), "Volumes");
            if (list == null) {
                return;
            }
            for (uint i = 0; i < list.get_length (); i++) {
                var entry = list.get_object_element (i);
                var name = Jx.str (entry, "VolumeName");
                volumes.foreach ((volume) => {
                    if (volume.name == name) {
                        volume.size = Jx.num (entry, "Size");
                    }
                });
            }
        }

        /* ---- Containers ---- */

        public async GenericArray<Container> containers (Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<Container> ();
            var node = yield get_json ("/containers/json?all=true", cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (Container.from_json (element.get_object ()));
                });
            }
            return result;
        }

        public async Json.Object inspect_container (string id, Cancellable? cancellable = null) throws GLib.Error {
            var node = yield get_json ("/containers/%s/json".printf (encode (id)), cancellable);
            return node.get_object ();
        }

        /* action: start, stop, restart, kill, pause, unpause. A container that already is there is not an error. */
        public async void container_action (string id, string action, Cancellable? cancellable = null) throws GLib.Error {
            var query = action == "stop" || action == "restart" ? "?timeout=10" : "";
            yield call ("POST", "/containers/%s/%s%s".printf (encode (id), action, query), null, null, null,
                        cancellable);
        }

        public async void remove_container (string id, bool force = false, bool volumes = false,
                                            Cancellable? cancellable = null) throws GLib.Error {
            yield call ("DELETE", "/containers/%s?force=%s&v=%s".printf (encode (id), force.to_string (),
                                                                         volumes.to_string ()),
                        null, null, null, cancellable);
        }

        public async void rename_container (string id, string name, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/containers/%s/rename?name=%s".printf (encode (id), encode (name)), null, null, null,
                        cancellable);
        }

        public async int prune_containers (Cancellable? cancellable = null) throws GLib.Error {
            var response = yield call ("POST", "/containers/prune", null, null, null, cancellable);
            var node = response.json ();
            return node != null && node.get_node_type () == Json.NodeType.ARRAY ? (int) node.get_array ().get_length () : 0;
        }

        /* spec is the body of "create": see the libpod SpecGenerator. Returns the new id. */
        public async string create_container (Json.Node spec, Cancellable? cancellable = null) throws GLib.Error {
            var response = yield call ("POST", "/containers/create", json_body (spec), "application/json", null,
                                       cancellable);
            return Jx.str (response.json ().get_object (), "Id");
        }

        /* Follows or reads a container's output. A container with a terminal sends plain bytes, others framed ones. */
        public async void logs (string id, bool follow, int tail, bool timestamps, bool tty,
                                FrameDecoder.FrameFunc on_output, Cancellable? cancellable = null) throws GLib.Error {
            var path = "%s/containers/%s/logs?stdout=true&stderr=true&follow=%s&tail=%s&timestamps=%s".printf (
                API, encode (id), follow.to_string (), tail < 0 ? "all" : tail.to_string (), timestamps.to_string ());
            var decoder = new FrameDecoder ();
            yield http.stream ("GET", path, (chunk) => {
                if (tty) {
                    on_output (FrameDecoder.STDOUT, chunk);
                } else {
                    decoder.push (chunk, on_output);
                }
            }, null, null, null, cancellable);
        }

        public delegate void SampleFunc (Sample sample);

        public async void stats (string id, SampleFunc on_sample, Cancellable? cancellable = null) throws GLib.Error {
            var splitter = new LineSplitter ();
            yield http.stream ("GET", "%s/containers/stats?containers=%s&stream=true".printf (API, encode (id)),
                               (chunk) => {
                splitter.push (chunk, (line) => {
                    var root = Jx.parse_object (line);
                    var list = root != null ? Jx.arr (root, "Stats") : null;
                    if (list != null && list.get_length () > 0) {
                        on_sample (Sample.from_json (list.get_object_element (0)));
                    }
                });
            }, null, null, null, cancellable);
        }

        /* One reading of several running containers at once: id to sample */
        public async HashTable<string, Sample> stats_once (string[] ids, Cancellable? cancellable = null) throws GLib.Error {
            var table = new HashTable<string, Sample> (str_hash, str_equal);
            if (ids.length == 0) {
                return table;
            }
            var query = new StringBuilder ();
            foreach (var id in ids) {
                query.append_printf ("&containers=%s", encode (id));
            }
            var node = yield get_json ("/containers/stats?stream=false" + query.str, cancellable);
            var list = node != null && node.get_node_type () == Json.NodeType.OBJECT ?
                Jx.arr (node.get_object (), "Stats") : null;
            if (list != null) {
                for (uint i = 0; i < list.get_length (); i++) {
                    var entry = list.get_object_element (i);
                    table[Jx.str (entry, "ContainerID")] = Sample.from_json (entry);
                }
            }
            return table;
        }

        /* A tar of one path inside the container; Files uses it to list and copy */
        public async Bytes archive (string id, string path, Cancellable? cancellable = null) throws GLib.Error {
            var response = yield call ("GET", "/containers/%s/archive?path=%s".printf (encode (id), encode (path)),
                                       null, null, null, cancellable);
            return response.body;
        }

        public async void put_archive (string id, string path, Bytes tar, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("PUT", "/containers/%s/archive?path=%s".printf (encode (id), encode (path)), tar,
                        "application/x-tar", null, cancellable);
        }

        /* ---- Exec ---- */

        public async string exec_create (string id, string[] command, bool tty = true, string[] env = {},
                                         Cancellable? cancellable = null) throws GLib.Error {
            var builder = new Json.Builder ();
            builder.begin_object ();
            builder.set_member_name ("AttachStdin").add_boolean_value (true);
            builder.set_member_name ("AttachStdout").add_boolean_value (true);
            builder.set_member_name ("AttachStderr").add_boolean_value (true);
            builder.set_member_name ("Tty").add_boolean_value (tty);
            builder.set_member_name ("Cmd").begin_array ();
            foreach (var word in command) {
                builder.add_string_value (word);
            }
            builder.end_array ();
            builder.set_member_name ("Env").begin_array ();
            foreach (var variable in env) {
                builder.add_string_value (variable);
            }
            builder.end_array ();
            builder.end_object ();
            var response = yield call ("POST", "/containers/%s/exec".printf (encode (id)),
                                       json_body (builder.get_root ()), "application/json", null, cancellable);
            return Jx.str (response.json ().get_object (), "Id");
        }

        /* Starts the session and leaves HTTP: the caller reads and writes the terminal on the result */
        public async Upgraded exec_start (string exec_id, bool tty = true, Cancellable? cancellable = null) throws GLib.Error {
            var body = "{\"Detach\":false,\"Tty\":%s}".printf (tty.to_string ());
            return yield http.upgrade ("POST", "%s/exec/%s/start".printf (API, encode (exec_id)),
                                       new Bytes (body.data), "application/json", cancellable);
        }

        public async void exec_resize (string exec_id, int width, int height, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/exec/%s/resize?w=%d&h=%d".printf (encode (exec_id), width, height), null, null,
                        null, cancellable);
        }

        public async int exec_exit_code (string exec_id, Cancellable? cancellable = null) throws GLib.Error {
            var node = yield get_json ("/exec/%s/json".printf (encode (exec_id)), cancellable);
            return (int) Jx.num (node.get_object (), "ExitCode");
        }

        /* ---- Images ---- */

        public async GenericArray<Image> images (Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<Image> ();
            var node = yield get_json ("/images/json", cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (Image.from_json (element.get_object ()));
                });
            }
            return result;
        }

        public async void remove_image (string id, bool force = false, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("DELETE", "/images/%s?force=%s".printf (encode (id), force.to_string ()), null, null, null,
                        cancellable);
        }

        public async void tag_image (string id, string repo, string tag, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/images/%s/tag?repo=%s&tag=%s".printf (encode (id), encode (repo), encode (tag)),
                        null, null, null, cancellable);
        }

        public async void prune_images (bool all = false, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/images/prune?all=%s".printf (all.to_string ()), null, null, null, cancellable);
        }

        public delegate void ProgressFunc (string line);

        /* Pulls a reference such as docker.io/library/nginx:1.27. on_progress gets each line Podman prints. */
        public async void pull_image (string reference, ProgressFunc on_progress, string? auth = null,
                                      Cancellable? cancellable = null) throws GLib.Error {
            var splitter = new LineSplitter ();
            string? failure = null;
            string[]? headers = auth != null ? new string[] { "X-Registry-Auth: " + auth } : null;
            yield http.stream ("POST", "%s/images/pull?reference=%s".printf (API, encode (reference)), (chunk) => {
                splitter.push (chunk, (line) => {
                    var event = Jx.parse_object (line);
                    if (event == null) {
                        return;
                    }
                    var error = Jx.str (event, "error");
                    if (error != "") {
                        failure = error;
                    }
                    var text = Jx.str (event, "stream").strip ();
                    if (text != "") {
                        on_progress (text);
                    }
                });
            }, null, null, headers, cancellable);
            if (failure != null) {
                throw new ApiError.FAILED ("%s", failure);
            }
        }

        public async GenericArray<SearchResult> search_images (string term, int limit = 25,
                                                               Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<SearchResult> ();
            var node = yield get_json ("/images/search?term=%s&limit=%d".printf (encode (term), limit), cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (SearchResult.from_json (element.get_object ()));
                });
            }
            return result;
        }

        /* ---- Volumes and networks ---- */

        public async GenericArray<Volume> volumes (Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<Volume> ();
            var node = yield get_json ("/volumes/json", cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (Volume.from_json (element.get_object ()));
                });
            }
            return result;
        }

        public async void create_volume (string name, Cancellable? cancellable = null) throws GLib.Error {
            var body = "{\"Name\":%s}".printf (Json.to_string (new Json.Node.alloc ().init_string (name), false));
            yield call ("POST", "/volumes/create", new Bytes (body.data), "application/json", null, cancellable);
        }

        public async void remove_volume (string name, bool force = false, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("DELETE", "/volumes/%s?force=%s".printf (encode (name), force.to_string ()), null, null,
                        null, cancellable);
        }

        public async void prune_volumes (Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/volumes/prune", null, null, null, cancellable);
        }

        public async GenericArray<Network> networks (Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<Network> ();
            var node = yield get_json ("/networks/json", cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (Network.from_json (element.get_object ()));
                });
            }
            return result;
        }

        public async void create_network (string name, Cancellable? cancellable = null) throws GLib.Error {
            var body = "{\"name\":%s,\"dns_enabled\":true}".printf (
                Json.to_string (new Json.Node.alloc ().init_string (name), false));
            yield call ("POST", "/networks/create", new Bytes (body.data), "application/json", null, cancellable);
        }

        public async void remove_network (string name, bool force = false, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("DELETE", "/networks/%s?force=%s".printf (encode (name), force.to_string ()), null, null,
                        null, cancellable);
        }

        public async void prune_networks (Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/networks/prune", null, null, null, cancellable);
        }

        /* ---- Pods and Kubernetes YAML ---- */

        public async GenericArray<Pod> pods (Cancellable? cancellable = null) throws GLib.Error {
            var result = new GenericArray<Pod> ();
            var node = yield get_json ("/pods/json", cancellable);
            if (node != null && node.get_node_type () == Json.NodeType.ARRAY) {
                node.get_array ().foreach_element ((array, index, element) => {
                    result.add (Pod.from_json (element.get_object ()));
                });
            }
            return result;
        }

        /* action: start, stop, restart, kill, pause, unpause */
        public async void pod_action (string id, string action, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("POST", "/pods/%s/%s".printf (encode (id), action), null, null, null, cancellable);
        }

        public async void remove_pod (string id, bool force = true, Cancellable? cancellable = null) throws GLib.Error {
            yield call ("DELETE", "/pods/%s?force=%s".printf (encode (id), force.to_string ()), null, null, null,
                        cancellable);
        }

        /* Creates what the YAML describes. Returns the ids of the pods it made. */
        public async string[] play_kube (Bytes yaml, bool start = true, bool replace = false,
                                         Cancellable? cancellable = null) throws GLib.Error {
            var response = yield call ("POST", "/play/kube?start=%s&replace=%s".printf (start.to_string (),
                                                                                       replace.to_string ()),
                                       yaml, "application/yaml", null, cancellable);
            string[] pods = {};
            var node = response.json ();
            if (node != null && node.get_node_type () == Json.NodeType.OBJECT) {
                var list = Jx.arr (node.get_object (), "Pods");
                if (list != null) {
                    for (uint i = 0; i < list.get_length (); i++) {
                        pods += Jx.str (list.get_object_element (i), "ID");
                    }
                }
            }
            return pods;
        }

        public async void down_kube (Bytes yaml, Cancellable? cancellable = null) throws GLib.Error {
            // The YAML says which pods, volumes and networks to take down again
            yield call ("DELETE", "/play/kube", yaml, "application/yaml", null, cancellable);
        }

        /* ---- Events ---- */

        public delegate void EventFunc (string type, string action, string name);

        /* Runs until cancelled or the service goes away */
        public async void events (EventFunc on_event, Cancellable? cancellable = null) throws GLib.Error {
            var splitter = new LineSplitter ();
            yield http.stream ("GET", API + "/events?stream=true", (chunk) => {
                splitter.push (chunk, (line) => {
                    var event = Jx.parse_object (line);
                    if (event == null) {
                        return;
                    }
                    var actor = Jx.obj (event, "Actor");
                    var attributes = actor != null ? Jx.obj (actor, "Attributes") : null;
                    on_event (Jx.str (event, "Type"), Jx.str (event, "Action"),
                              attributes != null ? Jx.str (attributes, "name") : "");
                });
            }, null, null, null, cancellable);
        }
    }
}
