/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What the list calls of the libpod API return, as plain objects */
namespace Podman {
    /* Reads one member without failing on a missing or null one */
    namespace Jx {
        public string str (Json.Object o, string name, string fallback = "") {
            return o.get_string_member_with_default (name, fallback);
        }

        public int64 num (Json.Object o, string name, int64 fallback = 0) {
            return o.get_int_member_with_default (name, fallback);
        }

        public bool flag (Json.Object o, string name, bool fallback = false) {
            return o.get_boolean_member_with_default (name, fallback);
        }

        public Json.Object? obj (Json.Object o, string name) {
            if (!o.has_member (name) || o.get_member (name).get_node_type () != Json.NodeType.OBJECT) {
                return null;
            }
            return o.get_object_member (name);
        }

        public Json.Array? arr (Json.Object o, string name) {
            if (!o.has_member (name) || o.get_member (name).get_node_type () != Json.NodeType.ARRAY) {
                return null;
            }
            return o.get_array_member (name);
        }

        public string[] strings (Json.Object o, string name) {
            string[] result = {};
            var array = arr (o, name);
            if (array != null) {
                for (uint i = 0; i < array.get_length (); i++) {
                    if (array.get_element (i).get_node_type () == Json.NodeType.VALUE) {
                        result += array.get_string_element (i);
                    }
                }
            }
            return result;
        }

        public HashTable<string, string> labels (Json.Object o, string name = "Labels") {
            var table = new HashTable<string, string> (str_hash, str_equal);
            var map = obj (o, name);
            if (map != null) {
                foreach (var key in map.get_members ()) {
                    table.replace (key, map.get_string_member_with_default (key, ""));
                }
            }
            return table;
        }

        public Json.Object? parse_object (string text) {
            try {
                var parser = new Json.Parser ();
                parser.load_from_data (text);
                var root = parser.get_root ();
                return root != null && root.get_node_type () == Json.NodeType.OBJECT ? root.get_object () : null;
            } catch (GLib.Error e) {
                return null;
            }
        }
    }

    public const string COMPOSE_PROJECT_LABEL = "com.docker.compose.project";
    public const string ASPIRE_RUN_LABEL = "com.microsoft.developer.usvc-dev.creatorProcessId";
    public const string ASPIRE_PERSISTENT_LABEL = "com.microsoft.developer.usvc-dev.persistent";

    public class Port : Object {
        public string host_ip { get; set; default = ""; }
        public uint host_port { get; set; }
        public uint container_port { get; set; }
        public uint range { get; set; default = 1; }
        public string protocol { get; set; default = "tcp"; }

        public static Port from_json (Json.Object o) {
            return new Port () {
                host_ip = Jx.str (o, "host_ip"),
                host_port = (uint) Jx.num (o, "host_port"),
                container_port = (uint) Jx.num (o, "container_port"),
                range = (uint) Jx.num (o, "range", 1),
                protocol = Jx.str (o, "protocol", "tcp")
            };
        }

        /* "8080→80", "8000-8009→8000-8009" or "8080→80/udp" */
        public string to_label () {
            var host = range > 1 ? "%u-%u".printf (host_port, host_port + range - 1) : host_port.to_string ();
            var inner = range > 1 ? "%u-%u".printf (container_port, container_port + range - 1) :
                                    container_port.to_string ();
            return "%s→%s%s".printf (host, inner, protocol == "tcp" ? "" : "/" + protocol);
        }

        /* Only a TCP port that listens for this computer can be opened in a browser */
        public bool is_web_reachable () {
            return host_port != 0 && protocol == "tcp" &&
                   (host_ip == "" || host_ip == "0.0.0.0" || host_ip == "::" || host_ip == "127.0.0.1");
        }
    }

    public enum Health {
        NONE,
        STARTING,
        HEALTHY,
        UNHEALTHY
    }

    public class Container : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string image { get; set; default = ""; }
        public string state { get; set; default = ""; }
        /* Podman's own words: "Up 3 hours (healthy)" */
        public string status { get; set; default = ""; }
        public int64 created { get; set; }
        public int exit_code { get; set; }
        public int64 started_at { get; set; }
        public int64 exited_at { get; set; }
        public string[] networks = {};
        public string pod_id { get; set; default = ""; }
        public string pod_name { get; set; default = ""; }
        public bool is_infra { get; set; }
        public HashTable<string, string> labels { get; set; }
        public GenericArray<Port> ports { get; set; default = new GenericArray<Port> (); }

        public bool running { get { return state == "running"; } }
        public bool paused { get { return state == "paused"; } }
        public bool failed { get { return state == "exited" && exit_code != 0; } }

        public string short_id { owned get { return id.length > 12 ? id.substring (0, 12) : id; } }

        /* Aspire's orchestrator labels everything it starts */
        public bool is_aspire {
            get { return labels != null && labels.contains (ASPIRE_RUN_LABEL); }
        }

        /* The process that started it: one number per run of the app host */
        public string aspire_run {
            owned get { return labels != null ? (labels.lookup (ASPIRE_RUN_LABEL) ?? "") : ""; }
        }

        /* Persistent resources outlive a run of the app host on purpose */
        public bool aspire_persistent {
            get { return labels != null && labels.lookup (ASPIRE_PERSISTENT_LABEL) == "true"; }
        }

        /* "Mojo" from the network "aspire-persistent-network-6ec612eb-Mojo", which every resource of one app joins */
        public string aspire_app {
            owned get {
                foreach (var network in networks) {
                    const string PREFIX = "aspire-persistent-network-";
                    if (network.has_prefix (PREFIX)) {
                        var rest = network.substring (PREFIX.length);
                        var dash = rest.index_of_char ('-');
                        if (dash >= 0 && dash + 1 < rest.length) {
                            return rest.substring (dash + 1);
                        }
                    }
                }
                return "";
            }
        }

        public string? compose_project {
            owned get { return labels != null ? labels.lookup (COMPOSE_PROJECT_LABEL) : null; }
        }

        public Health health {
            get {
                if (status.contains ("(unhealthy)")) {
                    return Health.UNHEALTHY;
                }
                if (status.contains ("(healthy)")) {
                    return Health.HEALTHY;
                }
                if (status.contains ("(health: starting)")) {
                    return Health.STARTING;
                }
                return Health.NONE;
            }
        }

        public static Container from_json (Json.Object o) {
            var names = Jx.strings (o, "Names");
            var container = new Container () {
                id = Jx.str (o, "Id"),
                name = names.length > 0 ? names[0] : Jx.str (o, "Id").substring (0, 12),
                image = Jx.str (o, "Image"),
                state = Jx.str (o, "State"),
                status = Jx.str (o, "Status"),
                exit_code = (int) Jx.num (o, "ExitCode"),
                started_at = (int64) Jx.num (o, "StartedAt"),
                exited_at = (int64) Jx.num (o, "ExitedAt"),
                networks = Jx.strings (o, "Networks"),
                pod_id = Jx.str (o, "Pod"),
                pod_name = Jx.str (o, "PodName"),
                is_infra = Jx.flag (o, "IsInfra"),
                labels = Jx.labels (o)
            };
            var created = new DateTime.from_iso8601 (Jx.str (o, "Created"), null);
            container.created = created != null ? created.to_unix () : 0;
            var ports = Jx.arr (o, "Ports");
            if (ports != null) {
                for (uint i = 0; i < ports.get_length (); i++) {
                    container.ports.add (Port.from_json (ports.get_object_element (i)));
                }
            }
            return container;
        }
    }

    public class Image : Object {
        public string id { get; set; default = ""; }
        public string[] tags = {};
        public int64 size { get; set; }
        public int64 created { get; set; }
        /* How many containers were made from it */
        public int containers { get; set; }
        public bool dangling { get; set; }
        public string digest { get; set; default = ""; }

        public string short_id { owned get { return id.length > 12 ? id.substring (0, 12) : id; } }

        /* repository:tag, or the short id for an image that lost its name */
        public string title {
            owned get { return tags.length > 0 ? tags[0] : "<none> (%s)".printf (short_id); }
        }

        public static Image from_json (Json.Object o) {
            return new Image () {
                id = Jx.str (o, "Id"),
                tags = Jx.strings (o, "RepoTags"),
                size = Jx.num (o, "Size"),
                created = Jx.num (o, "Created"),
                containers = (int) Jx.num (o, "Containers"),
                dangling = Jx.flag (o, "Dangling"),
                digest = Jx.str (o, "Digest")
            };
        }
    }

    public class Volume : Object {
        public string name { get; set; default = ""; }
        public string driver { get; set; default = "local"; }
        public string mountpoint { get; set; default = ""; }
        public int64 created { get; set; }
        public bool anonymous { get; set; }
        public int mounts { get; set; }
        /* From the disk usage call; -1 when not known */
        public int64 size { get; set; default = -1; }

        public static Volume from_json (Json.Object o) {
            var created = new DateTime.from_iso8601 (Jx.str (o, "CreatedAt"), null);
            return new Volume () {
                name = Jx.str (o, "Name"),
                driver = Jx.str (o, "Driver", "local"),
                mountpoint = Jx.str (o, "Mountpoint"),
                created = created != null ? created.to_unix () : 0,
                anonymous = Jx.flag (o, "Anonymous"),
                mounts = (int) Jx.num (o, "MountCount")
            };
        }
    }

    public class Network : Object {
        public string name { get; set; default = ""; }
        public string id { get; set; default = ""; }
        public string driver { get; set; default = ""; }
        public string[] subnets = {};
        public bool internal { get; set; }
        public bool dns_enabled { get; set; }
        public int64 created { get; set; }

        /* podman is the network every container joins unless told otherwise; it can't be removed */
        public bool is_default { get { return name == "podman"; } }

        public static Network from_json (Json.Object o) {
            string[] subnets = {};
            var list = Jx.arr (o, "subnets");
            if (list != null) {
                for (uint i = 0; i < list.get_length (); i++) {
                    subnets += Jx.str (list.get_object_element (i), "subnet");
                }
            }
            var created = new DateTime.from_iso8601 (Jx.str (o, "created"), null);
            return new Network () {
                name = Jx.str (o, "name"),
                id = Jx.str (o, "id"),
                driver = Jx.str (o, "driver"),
                subnets = subnets,
                internal = Jx.flag (o, "internal"),
                dns_enabled = Jx.flag (o, "dns_enabled"),
                created = created != null ? created.to_unix () : 0
            };
        }
    }

    public class Pod : Object {
        public string id { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string status { get; set; default = ""; }
        public int64 created { get; set; }
        /* The ids of the member containers */
        public string[] container_ids = {};

        public bool running { get { return status == "Running"; } }

        public static Pod from_json (Json.Object o) {
            string[] ids = {};
            var members = Jx.arr (o, "Containers");
            if (members != null) {
                for (uint i = 0; i < members.get_length (); i++) {
                    ids += Jx.str (members.get_object_element (i), "Id");
                }
            }
            var created = new DateTime.from_iso8601 (Jx.str (o, "Created"), null);
            return new Pod () {
                id = Jx.str (o, "Id"),
                name = Jx.str (o, "Name"),
                status = Jx.str (o, "Status"),
                created = created != null ? created.to_unix () : 0,
                container_ids = ids
            };
        }
    }

    /* One line of "podman search" */
    public class SearchResult : Object {
        public string index { get; set; default = ""; }
        public string name { get; set; default = ""; }
        public string description { get; set; default = ""; }
        public int stars { get; set; }
        public bool official { get; set; }

        public static SearchResult from_json (Json.Object o) {
            return new SearchResult () {
                index = Jx.str (o, "Index"),
                name = Jx.str (o, "Name"),
                description = Jx.str (o, "Description"),
                stars = (int) Jx.num (o, "Stars"),
                // Podman reports "[OK]" for an official image; a few registries use a flag
                official = Jx.str (o, "Official") != "" || Jx.flag (o, "Official")
            };
        }
    }

    /* The facts the window's status bar and the empty state need */
    public class SystemInfo : Object {
        public string version { get; set; default = ""; }
        public string os { get; set; default = ""; }
        public bool rootless { get; set; default = true; }
        public int cpus { get; set; }
        public int64 memory_total { get; set; }
    }

    /* One sample of "container stats", already reduced to what a graph needs */
    public class Sample : Object {
        public double cpu_percent { get; set; }
        public int64 memory_usage { get; set; }
        public int64 memory_limit { get; set; }
        public int64 net_in { get; set; }
        public int64 net_out { get; set; }
        public int64 block_in { get; set; }
        public int64 block_out { get; set; }
        public int64 pids { get; set; }

        public static Sample? from_json (Json.Object entry) {
            // libpod reports the share of one core in percent, as docker stats does
            return new Sample () {
                cpu_percent = entry.get_double_member_with_default ("CPU", 0.0),
                memory_usage = Jx.num (entry, "MemUsage"),
                memory_limit = Jx.num (entry, "MemLimit"),
                net_in = total_of (entry, "Network", "RxBytes"),
                net_out = total_of (entry, "Network", "TxBytes"),
                block_in = Jx.num (entry, "BlockInput"),
                block_out = Jx.num (entry, "BlockOutput"),
                pids = Jx.num (entry, "PIDs")
            };
        }

        private static int64 total_of (Json.Object entry, string group, string key) {
            var map = Jx.obj (entry, group);
            int64 total = 0;
            if (map != null) {
                foreach (var name in map.get_members ()) {
                    var each = Jx.obj (map, name);
                    if (each != null) {
                        total += Jx.num (each, key);
                    }
                }
            }
            return total;
        }
    }
}
