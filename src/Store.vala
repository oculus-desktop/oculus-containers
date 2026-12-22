/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* What the window shows: Podman's lists, kept fresh by its event stream (no polling for lists) */
public class Containers.Store : Object {
    public Podman.Client client { get; private set; default = new Podman.Client (); }

    public GenericArray<Podman.Container> containers { get; private set; default = new GenericArray<Podman.Container> (); }
    public GenericArray<Podman.Image> images { get; private set; default = new GenericArray<Podman.Image> (); }
    public GenericArray<Podman.Volume> volumes { get; private set; default = new GenericArray<Podman.Volume> (); }
    public GenericArray<Podman.Network> networks { get; private set; default = new GenericArray<Podman.Network> (); }
    public GenericArray<Podman.Pod> pods { get; private set; default = new GenericArray<Podman.Pod> (); }
    /* Running containers' current load, by id; refreshed every few seconds while something runs */
    public HashTable<string, Podman.Sample> samples { get; private set; default = new HashTable<string, Podman.Sample> (str_hash, str_equal); }
    public Podman.SystemInfo? info { get; private set; }

    /* False while Podman does not answer (it is not running for this person, or it was stopped) */
    public bool available { get; private set; default = false; }
    public bool loaded { get; private set; default = false; }

    public signal void changed ();
    public signal void failed (string title, string details);

    private Cancellable cancellable = new Cancellable ();
    private uint refresh_timer = 0;
    private uint sample_timer = 0;
    private bool refreshing = false;
    private bool refresh_again = false;

    public void start () {
        watch.begin ();
        sample_timer = Timeout.add_seconds (3, () => {
            sample.begin ();
            return Source.CONTINUE;
        });
    }

    public void stop () {
        cancellable.cancel ();
        if (refresh_timer != 0) {
            Source.remove (refresh_timer);
            refresh_timer = 0;
        }
        if (sample_timer != 0) {
            Source.remove (sample_timer);
            sample_timer = 0;
        }
    }

    private static async void pause (uint seconds) {
        Timeout.add_seconds (seconds, () => {
            pause.callback ();
            return Source.REMOVE;
        });
        yield;
    }

    /* Stays connected to Podman's events; when it goes away, tries again every few seconds */
    private async void watch () {
        while (!cancellable.is_cancelled ()) {
            try {
                info = yield client.info (cancellable);
                yield refresh ();
                yield client.events ((type, action, name) => {
                    // Exec and health checks are frequent and change nothing a list shows
                    if (!action.has_prefix ("exec") && !action.has_prefix ("health")) {
                        schedule_refresh ();
                    }
                }, cancellable);
            } catch (GLib.Error e) {
                if (cancellable.is_cancelled ()) {
                    return;
                }
            }
            if (available || !loaded) {
                available = false;
                loaded = true;
                changed ();
            }
            yield pause (3);
        }
    }

    /* A burst of events (a pod starting touches many containers) makes one refresh */
    private void schedule_refresh () {
        if (refresh_timer != 0) {
            return;
        }
        refresh_timer = Timeout.add (200, () => {
            refresh_timer = 0;
            refresh.begin ();
            return Source.REMOVE;
        });
    }

    public async void refresh () {
        if (refreshing) {
            refresh_again = true;
            return;
        }
        refreshing = true;
        try {
            do {
                refresh_again = false;
                containers = yield client.containers (cancellable);
                images = yield client.images (cancellable);
                volumes = yield client.volumes (cancellable);
                networks = yield client.networks (cancellable);
                pods = yield client.pods (cancellable);
                try {
                    yield client.fill_volume_sizes (volumes, cancellable);
                } catch (GLib.Error e) {
                    // Sizes are a nicety: a volume without one shows none
                }
                available = true;
                loaded = true;
                changed ();
            } while (refresh_again);
        } catch (GLib.Error e) {
            // The events loop notices a Podman that went away and reports it
        }
        refreshing = false;
    }

    private async void sample () {
        if (!available) {
            return;
        }
        string[] ids = {};
        foreach (var container in containers) {
            if (container.running) {
                ids += container.id;
            }
        }
        try {
            samples = yield client.stats_once (ids, cancellable);
            changed_samples ();
        } catch (GLib.Error e) {
            // A container stopped between the list and the reading
        }
    }

    public signal void changed_samples ();

    public Podman.Container? find_container (string id) {
        foreach (var container in containers) {
            if (container.id == id) {
                return container;
            }
        }
        return null;
    }

    public int running_count () {
        var count = 0;
        foreach (var container in containers) {
            if (container.running && !container.is_infra) {
                count++;
            }
        }
        return count;
    }

    public int64 images_size () {
        int64 total = 0;
        foreach (var image in images) {
            total += image.size;
        }
        return total;
    }

    /* One change to Podman, then a refresh. A failure is shown to the person; the result says whether it worked. */
    public async bool perform (string verb, string target, string failure) {
        var ok = true;
        try {
            switch (verb) {
                case "container-remove": yield client.remove_container (target, true); break;
                case "pod-remove": yield client.remove_pod (target, true); break;
                case "image-remove": yield client.remove_image (target, false); break;
                case "volume-remove": yield client.remove_volume (target, false); break;
                case "volume-create": yield client.create_volume (target); break;
                case "network-remove": yield client.remove_network (target, false); break;
                case "network-create": yield client.create_network (target); break;
                case "prune-containers": yield client.prune_containers (); break;
                case "prune-images": yield client.prune_images (true); break;
                case "prune-volumes": yield client.prune_volumes (); break;
                case "prune-networks": yield client.prune_networks (); break;
                default:
                    var colon = verb.index_of_char (':');
                    var kind = verb.substring (0, colon);
                    var action = verb.substring (colon + 1);
                    if (kind == "container") {
                        yield client.container_action (target, action);
                    } else {
                        yield client.pod_action (target, action);
                    }
                    break;
            }
        } catch (GLib.Error e) {
            ok = false;
            report (failure, e);
        }
        yield refresh ();
        return ok;
    }

    public async void deploy (Bytes yaml, bool start, bool replace) {
        try {
            yield client.play_kube (yaml, start, replace);
        } catch (GLib.Error e) {
            report (_("The YAML could not be deployed"), e);
        }
        yield refresh ();
    }

    /* A failed action becomes a message for the window instead of an exception */
    public void report (string title, GLib.Error e) {
        if (e is IOError.CANCELLED) {
            return;
        }
        failed (title, e.message);
    }
}
