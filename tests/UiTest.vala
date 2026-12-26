/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The window and its dialogs against the stand-in for Podman. Everything it touches is private to the run: the
 * Podman socket, the session bus, the home folder, the keyring (libsecret's file backend) and the web browser
 * (a script that writes down the address). */

using Containers;

const string BASE = "/v5.0.0/libpod";
const string EVENTS = "GET " + BASE + "/events?stream=true";

string root;
/* Never released: finalizing it waits half a minute for the connection GTK still holds */
TestDBus bus;
string browser_log;
string socket_path;
FakeServer server;

delegate bool Check ();

void wait_until (Check check, string what, int seconds = 20) {
    var deadline = get_monotonic_time () + seconds * 1000000;
    while (!check ()) {
        if (get_monotonic_time () > deadline) {
            error ("Timed out waiting for %s", what);
        }
        if (!MainContext.default ().iteration (false)) {
            Thread.usleep (2000);
        }
    }
}

/* Lets what was started run, for checking that nothing happened */
void settle (int milliseconds = 200) {
    var until = get_monotonic_time () + milliseconds * 1000;
    wait_until (() => get_monotonic_time () > until, "time to pass");
}

/* ---- Looking at widgets ---- */

void collect (Gtk.Widget from, Type type, GenericArray<Gtk.Widget> into) {
    if (from.get_type ().is_a (type)) {
        into.add (from);
    }
    for (var child = from.get_first_child (); child != null; child = child.get_next_sibling ()) {
        collect (child, type, into);
    }
}

GenericArray<Gtk.Widget> all (Gtk.Widget from, Type type) {
    var found = new GenericArray<Gtk.Widget> ();
    collect (from, type, found);
    return found;
}

Gtk.Widget one (Gtk.Widget from, Type type) {
    var found = all (from, type);
    assert_cmpuint (found.length, CompareOperator.GT, 0);
    return found[0];
}

/* Every word on the labels below a widget */
string text_in (Gtk.Widget from) {
    var text = new StringBuilder ();
    foreach (var label in all (from, typeof (Gtk.Label))) {
        text.append (((Gtk.Label) label).label).append_c ('|');
    }
    return text.str;
}

Gtk.Button? find_button (Gtk.Widget from, string name) {
    foreach (var widget in all (from, typeof (Gtk.Button))) {
        var button = (Gtk.Button) widget;
        // A placeholder's button holds its words in labels of its own
        if (button.tooltip_text == name || button.label == name || (name + "|") in text_in (button)) {
            return button;
        }
    }
    return null;
}

void click (Gtk.Widget from, string name) {
    var button = find_button (from, name);
    if (button == null) {
        error ("No button “%s” in %s", name, text_in (from));
    }
    button.clicked ();
}

Row? find_row (Gtk.Widget from, string title) {
    foreach (var widget in all (from, typeof (Row))) {
        if (((Row) widget).title_label.label == title) {
            return (Row) widget;
        }
    }
    return null;
}

Row row_of (Gtk.Widget from, string title) {
    var row = find_row (from, title);
    if (row == null) {
        error ("No row “%s” in %s", title, text_in (from));
    }
    return row;
}

string titles (Gtk.Widget from) {
    string[] result = {};
    foreach (var widget in all (from, typeof (Row))) {
        result += ((Row) widget).title_label.label;
    }
    return string.joinv (",", result);
}

/* ---- Dialogs ---- */

Gtk.Window? find_window (Type type, string? primary = null) {
    var windows = Gtk.Window.get_toplevels ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        var window = (Gtk.Window) windows.get_item (i);
        if (window.visible && window.get_type ().is_a (type) &&
            (primary == null || ((Granite.MessageDialog) window).primary_text == primary)) {
            return window;
        }
    }
    return null;
}

Granite.MessageDialog message (string primary) {
    wait_until (() => find_window (typeof (Granite.MessageDialog), primary) != null, "the dialog " + primary);
    return (Granite.MessageDialog) find_window (typeof (Granite.MessageDialog), primary);
}

void answer (string primary, Gtk.ResponseType response) {
    message (primary).response (response);
}

Gtk.Entry entry_of (Gtk.Widget from, string placeholder) {
    foreach (var widget in all (from, typeof (Gtk.Entry))) {
        if (((Gtk.Entry) widget).placeholder_text == placeholder) {
            return (Gtk.Entry) widget;
        }
    }
    error ("No entry “%s”", placeholder);
}

void close_windows () {
    var windows = Gtk.Window.get_toplevels ();
    var open = new GenericArray<Gtk.Window> ();
    for (uint i = 0; i < windows.get_n_items (); i++) {
        open.add ((Gtk.Window) windows.get_item (i));
    }
    foreach (var window in open) {
        window.destroy ();
    }
}

string browser_opened () {
    string contents;
    try {
        FileUtils.get_contents (browser_log, out contents);
    } catch (FileError e) {
        // Nothing opened yet
        return "";
    }
    return contents;
}

/* ---- The stand-in ---- */

string container_json (string id, string name, string state, string extra = "") {
    return "{\"Id\":\"%s\",\"Names\":[\"%s\"],\"Image\":\"docker.io/library/%s:latest\",\"State\":\"%s\"%s}".printf (
        id, name, name, state, extra);
}

string containers_json () {
    var ASPIRE = "\"com.microsoft.developer.usvc-dev.creatorProcessId\"";
    var MOJO = ",\"Networks\":[\"aspire-persistent-network-6ec612eb-Mojo\"]";
    string[] list = {
        container_json ("web-id", "web", "running", ",\"Status\":\"Up 1 hour (healthy)\",\"Ports\":[" +
            "{\"host_port\":8080,\"container_port\":80},{\"host_port\":53,\"container_port\":53,\"protocol\":\"udp\"}," +
            "{\"host_port\":9000,\"container_port\":9000}]"),
        container_json ("worker-id", "worker", "exited", ",\"ExitCode\":1"),
        container_json ("sleeper-id", "sleeper", "paused"),
        container_json ("app-id", "shop-app", "running", ",\"Labels\":{\"com.docker.compose.project\":\"shop\"}"),
        container_json ("db-id", "shop-db", "exited", ",\"Labels\":{\"com.docker.compose.project\":\"shop\"}"),
        container_json ("api-id", "api", "running", ",\"Pod\":\"pod-id\",\"PodName\":\"backend\""),
        container_json ("infra-id", "backend-infra", "running",
                        ",\"Pod\":\"pod-id\",\"PodName\":\"backend\",\"IsInfra\":true"),
        container_json ("redis-id", "redis", "running", MOJO + ",\"Created\":\"2026-01-01T00:00:00Z\",\"Labels\":{" +
            ASPIRE + ":\"2\",\"com.microsoft.developer.usvc-dev.persistent\":\"true\"}"),
        container_json ("new-id", "api-new", "running",
                        MOJO + ",\"Created\":\"2026-02-01T00:00:00Z\",\"Labels\":{" + ASPIRE + ":\"2\"}"),
        container_json ("old-id", "api-old", "exited",
                        MOJO + ",\"Created\":\"2026-01-01T00:00:00Z\",\"Labels\":{" + ASPIRE + ":\"1\"}")
    };
    return "[" + string.joinv (",", list) + "]";
}

string open_stream () {
    return "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n";
}

void serve (string path, string json) {
    server.answers["GET " + BASE + path] = FakeServer.ok_json (json);
}

void make_podman () {
    try {
        server = new FakeServer (socket_path);
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
    server.accept_changes = true;
    serve ("/info", "{\"host\":{\"cpus\":4},\"version\":{\"Version\":\"6.2.1\"}}");
    serve ("/containers/json?all=true", containers_json ());
    serve ("/images/json", """[
        {"Id":"nginx-image","RepoTags":["docker.io/library/nginx:1.27"],"Size":2000000,"Containers":1,"Created":1700000000},
        {"Id":"0123456789abcdef","RepoTags":[],"Size":1000000},
        {"Id":"pg-image","RepoTags":["docker.io/library/alpine:3","localhost/alpine:mine"],"Size":3000000}]""");
    serve ("/volumes/json", """[{"Name":"data","Mountpoint":"/v/data","MountCount":2},
        {"Name":"ffffffffffffffffffffffff","Anonymous":true}]""");
    serve ("/system/df", """{"Volumes":[{"VolumeName":"data","Size":5000000}]}""");
    serve ("/networks/json", """[{"name":"podman","driver":"bridge","dns_enabled":true,"subnets":[{"subnet":"10.88.0.0/16"}]},
        {"name":"backend","driver":"bridge","internal":true}]""");
    serve ("/pods/json", """[{"Id":"pod-id","Name":"backend","Status":"Running","Containers":[{"Id":"a"},{"Id":"b"}]},
        {"Id":"old-pod","Name":"old","Status":"Exited","Containers":[{"Id":"c"}]},
        {"Id":"bad-pod","Name":"shaky","Status":"Degraded","Containers":[]}]""");
    server.answers[EVENTS] = open_stream ();
    server.held.add (EVENTS);
}

Store make_store () {
    var store = new Store ();
    store.start ();
    wait_until (() => store.loaded && server.streaming (EVENTS), "the first lists");
    return store;
}

/* The request that reads the load of everything running */
string stats_once_request (Store store) {
    var query = new StringBuilder ("GET " + BASE + "/containers/stats?stream=false");
    foreach (var container in store.containers) {
        if (container.running) {
            query.append ("&containers=" + container.id);
        }
    }
    return query.str;
}

int fixtures = 0;

class Fixture {
    public Store store;
    public MainWindow window;
    public Gtk.Application application;

    public Fixture () {
        make_podman ();
        application = new Gtk.Application ("com.oculusdesktop.containers.Test%d".printf (++fixtures),
                                           ApplicationFlags.NON_UNIQUE);
        try {
            application.register ();
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
        store = make_store ();
        window = new MainWindow (application, store);
        window.present ();
    }

    public void end () {
        store.stop ();
        close_windows ();
        server.shut_down ();
        settle (100);
    }

    public void show (string what) {
        ((ActionGroup) window).activate_action ("show", new Variant.string (what));
    }

    public void act (string name) {
        ((ActionGroup) window).activate_action (name, null);
    }

    /* The stack that holds the named child */
    public Gtk.Stack stack_with (string child) {
        foreach (var widget in all (window, typeof (Gtk.Stack))) {
            if (((Gtk.Stack) widget).get_child_by_name (child) != null) {
                return (Gtk.Stack) widget;
            }
        }
        error ("No stack with %s", child);
    }

    public string shown () {
        return stack_with ("unavailable").visible_child_name;
    }

    public ListPage page (string name) {
        return (ListPage) stack_with ("browse").get_child_by_name (name);
    }

    public void sent (string request) {
        wait_until (() => server.count (request) > 0, request);
    }
}

/* The window of the running case */
Fixture f;

/* ---- The cases' fixtures ---- */

/* A stand-in Podman with nothing left over from earlier cases and, if asked, the application's window on it */
class Case {
    private unowned TestFunc body;
    private bool window;
    private bool ready = false;

    public Case (TestFunc body, bool window) {
        this.body = body;
        this.window = window;
    }

    public void set_up () {
        FileUtils.remove (browser_log);
        FileUtils.remove (root + "/keyring");
        if (window) {
            f = new Fixture ();
        } else {
            make_podman ();
        }
        ready = true;
    }

    public void run () {
        body ();
    }

    /* GLib also calls this when it frees a case that never ran */
    public void tear_down () {
        if (!ready) {
            return;
        }
        ready = false;
        Environment.unset_variable ("CONTAINERS_SCREENSHOT");
        if (window) {
            f.end ();
            f = null;
        } else {
            close_windows ();
            server.shut_down ();
            settle (100);
        }
    }
}

GenericArray<Case> cases;

void add (TestSuite suite, string name, TestFunc body, bool window = true) {
    var fixture = new Case (body, window);
    cases.add (fixture);
    suite.add (new TestCase (name, fixture.set_up, (TestFixtureFunc) fixture.run, fixture.tear_down));
}

/* ---- Small things ---- */

void test_words () {
    var now = new DateTime.now_utc ().to_unix ();
    assert_cmpstr (Util.ago (0), CompareOperator.EQ, "");
    assert_cmpstr (Util.ago (now - 5), CompareOperator.EQ, "Just now");
    assert_cmpstr (Util.ago (now - 61), CompareOperator.EQ, "1 minute ago");
    assert_cmpstr (Util.ago (now - 3 * 3600), CompareOperator.EQ, "3 hours ago");
    assert_cmpstr (Util.ago (now - 3 * 86400), CompareOperator.EQ, "3 days ago");
    assert_cmpstr (Util.ago (now - 90 * 86400), CompareOperator.EQ, "3 months ago");
    assert_cmpstr (Util.ago (now - 800 * 86400), CompareOperator.EQ, "2 years ago");

    var container = new Podman.Container () { state = "running", started_at = now - 7200 };
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "Up since 2 hours ago");
    container.state = "paused";
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "Paused");
    container.state = "exited";
    container.exit_code = 2;
    container.exited_at = now - 120;
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "Exited (2) 2 minutes ago");
    assert_cmpstr (Util.state_class (container), CompareOperator.EQ, "state-error");
    container.state = "created";
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "Created");
    // Only one that exited with an error counts as failed
    assert_cmpstr (Util.state_class (container), CompareOperator.EQ, "state-off");
    container.state = "removing";
    container.exit_code = 0;
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "removing");
    assert_cmpstr (Util.state_class (container), CompareOperator.EQ, "state-off");
    container.status = "Up 3 hours";
    assert_cmpstr (Util.status_text (container), CompareOperator.EQ, "Up 3 hours");

    assert_cmpstr (Util.short_image ("docker.io/library/nginx:1"), CompareOperator.EQ, "nginx:1");
    assert_cmpstr (Util.short_image ("ghcr.io/a/b"), CompareOperator.EQ, "ghcr.io/a/b");
    assert_cmpstr (Util.short_image ("sha256:0123456789abcdef"), CompareOperator.EQ, "sha256:0123456789ab");
    assert_cmpstr (Util.qualify (" nginx "), CompareOperator.EQ, "docker.io/library/nginx");
    assert_cmpstr (Util.qualify ("grafana/grafana"), CompareOperator.EQ, "docker.io/grafana/grafana");
    assert_cmpstr (Util.qualify ("localhost/app"), CompareOperator.EQ, "localhost/app");
    assert_cmpstr (Util.qualify ("host:5000/app"), CompareOperator.EQ, "host:5000/app");
    assert_cmpstr (Util.registry_of ("ghcr.io/me/app"), CompareOperator.EQ, "ghcr.io");
}

void write_file (string path, string contents) {
    try {
        DirUtils.create_with_parents (Path.get_dirname (path), 0700);
        FileUtils.set_contents (path, contents);
    } catch (FileError e) {
        error ("%s", e.message);
    }
}

string app_host (string name, string launch_settings) {
    var folder = Path.build_filename (root, name);
    write_file (Path.build_filename (folder, "Properties", "launchSettings.json"), launch_settings);
    return folder;
}

void test_aspire_addresses () {
    assert_null (Aspire.lookup ("nothing"));
    Aspire.remember ("shop", "https://localhost:1");
    Aspire.remember ("other", "https://localhost:2");
    assert_cmpstr (Aspire.lookup ("shop"), CompareOperator.EQ, "https://localhost:1");
    Aspire.remember ("shop", null);
    assert_null (Aspire.lookup ("shop"));
    Aspire.remember ("never-saved", "");
    assert_cmpstr (Aspire.lookup ("other"), CompareOperator.EQ, "https://localhost:2");

    var secure = app_host ("secure", """{"profiles":{"a":{},"b":{"applicationUrl":"http://h:1;https://h:2"}}}""");
    assert_cmpstr (Aspire.from_project (File.new_for_path (secure)), CompareOperator.EQ, "https://h:2");
    var plain = app_host ("plain", """{"profiles":{"a":{"applicationUrl":"http://h:3"},"b":{"applicationUrl":"http://h:4"}}}""");
    assert_cmpstr (Aspire.from_project (File.new_for_path (plain)), CompareOperator.EQ, "http://h:3");
    var broken = app_host ("broken", "{");
    assert_null (Aspire.from_project (File.new_for_path (broken)));
    assert_null (Aspire.from_project (File.new_for_path (root + "/absent")));
}

/* ---- The store ---- */

void test_store () {
    var store = new Store ();
    var changes = 0;
    var failures = new GenericArray<string> ();
    store.changed.connect (() => changes++);
    store.failed.connect ((title, details) => failures.add (title + ": " + details));
    store.start ();
    wait_until (() => store.loaded && server.streaming (EVENTS), "the first lists");

    assert_true (store.available);
    assert_cmpstr (store.info.version, CompareOperator.EQ, "6.2.1");
    assert_cmpuint (store.containers.length, CompareOperator.EQ, 10);
    // The pod's infra container is not counted
    assert_cmpint (store.running_count (), CompareOperator.EQ, 5);
    assert_true (store.images_size () == 6000000);
    assert_true (store.volumes[0].size == 5000000);
    assert_nonnull (store.find_container ("web-id"));
    assert_null (store.find_container ("gone"));

    // Events that change no list are ignored; a burst of the others makes one refresh
    var LIST = "GET " + BASE + "/containers/json";
    var before = server.count (LIST);
    server.push (EVENTS, "{\"Type\":\"container\",\"Action\":\"exec_died\"}\n{\"Action\":\"health_status\"}\n");
    settle (500);
    assert_cmpint (server.count (LIST), CompareOperator.EQ, before);
    server.push (EVENTS, "{\"Action\":\"start\"}\n{\"Action\":\"die\"}\n{\"Action\":\"remove\"}\n");
    wait_until (() => server.count (LIST) == before + 1, "a refresh");
    settle (500);
    assert_cmpint (server.count (LIST), CompareOperator.EQ, before + 1);

    // The load of what runs is read every few seconds
    var request = stats_once_request (store);
    server.answers[request] = FakeServer.ok_json ("{\"Stats\":[{\"ContainerID\":\"web-id\",\"CPU\":7.5}]}");
    wait_until (() => store.samples.contains ("web-id"), "a sample");
    assert_cmpfloat (store.samples["web-id"].cpu_percent, CompareOperator.EQ, 7.5);

    string[,] changes_asked = {
        { "container-remove", "DELETE " + BASE + "/containers/x?force=true" },
        { "pod-remove", "DELETE " + BASE + "/pods/x?force=true" },
        { "image-remove", "DELETE " + BASE + "/images/x?force=false" },
        { "volume-remove", "DELETE " + BASE + "/volumes/x?force=false" },
        { "volume-create", "POST " + BASE + "/volumes/create" },
        { "network-remove", "DELETE " + BASE + "/networks/x?force=false" },
        { "network-create", "POST " + BASE + "/networks/create" },
        { "prune-containers", "POST " + BASE + "/containers/prune" },
        { "prune-images", "POST " + BASE + "/images/prune?all=true" },
        { "prune-volumes", "POST " + BASE + "/volumes/prune" },
        { "prune-networks", "POST " + BASE + "/networks/prune" },
        { "container:pause", "POST " + BASE + "/containers/x/pause" },
        { "pod:start", "POST " + BASE + "/pods/x/start" }
    };
    for (var i = 0; i < changes_asked.length[0]; i++) {
        var done = false;
        store.perform.begin (changes_asked[i, 0], "x", "failed", (obj, res) => {
            assert_true (store.perform.end (res));
            done = true;
        });
        wait_until (() => done, changes_asked[i, 0]);
        assert_cmpint (server.count (changes_asked[i, 1]), CompareOperator.EQ, 1);
    }
    assert_cmpuint (failures.length, CompareOperator.EQ, 0);

    server.accept_changes = false;
    var refused = false;
    store.perform.begin ("container:start", "x", "No start", (obj, res) => {
        refused = !store.perform.end (res);
    });
    wait_until (() => refused, "a refusal");
    store.deploy.begin (new Bytes ("kind: Pod".data), true, false);
    wait_until (() => failures.length == 2, "the deploy failure");
    assert_cmpstr (failures[0], CompareOperator.EQ, "No start: no such container");
    assert_cmpstr (failures[1], CompareOperator.EQ, "The YAML could not be deployed: no such container");
    store.report ("Cancelled", new IOError.CANCELLED ("stop"));
    assert_cmpuint (failures.length, CompareOperator.EQ, 2);

    // Podman stops
    server.shut_down ();
    wait_until (() => !store.available, "Podman to be missed");
    assert_true (store.loaded);
    store.stop ();
}

/* ---- The containers page ---- */

void test_window_lists () {
    wait_until (() => f.shown () == "pages", "the lists");
    var words = text_in (f.window);
    assert_true ("Rootless Podman 6.2.1 · 5 running · 3 images" in words);
    assert_true ("Get More" in words);
    // Nine containers: the infra one is Podman's own
    assert_true ("Containers|9|" in words);

    var page = f.page ("containers");
    // Groups first, by their keys, then the loose ones by name
    assert_cmpstr (titles (page), CompareOperator.EQ,
                   "Mojo,api-new,api-old,redis,shop,shop-app,shop-db,backend,api,sleeper,web,worker");
    var mojo = row_of (page, "Mojo");
    assert_cmpstr (mojo.subtitle_label.label, CompareOperator.EQ,
                   "Aspire app · 3 containers · 2 running · 1 left over from an earlier run");
    assert_cmpstr (row_of (page, "shop").subtitle_label.label, CompareOperator.EQ, "2 containers · 1 running");
    var web = text_in (row_of (page, "web"));
    assert_true ("web:latest|" in web);
    assert_true ("53→53/udp|+1|" in web);

    // A group folds and opens again
    var list = (Gtk.ListBox) one (page, typeof (Gtk.ListBox));
    list.row_activated (row_of (page, "shop"));
    assert_null (find_row (page, "shop-app"));
    list.row_activated (row_of (page, "shop"));
    assert_nonnull (find_row (page, "shop-app"));

    // The load arrives in the rows
    var request = stats_once_request (f.store);
    server.answers[request] = FakeServer.ok_json ("{\"Stats\":[{\"ContainerID\":\"web-id\",\"CPU\":12.5}]}");
    wait_until (() => "12.5%" in text_in (row_of (page, "web")), "the CPU column");
    assert_true ("—" in text_in (row_of (page, "shop-app")));

    var search = (Gtk.SearchEntry) one (f.window, typeof (Gtk.SearchEntry));
    search.text = "shop";
    wait_until (() => titles (page) == "shop,shop-app,shop-db", "the search");
    search.text = "nothing like it";
    wait_until (() => titles (page) == "", "no match");
    assert_cmpstr (((Granite.Placeholder) one (page, typeof (Granite.Placeholder))).title, CompareOperator.EQ,
                   "No Containers Found");
    search.text = "";
    wait_until (() => find_row (page, "web") != null, "everything again");

    var state = (Gtk.DropDown) one (f.window, typeof (Gtk.DropDown));
    state.selected = 2;
    assert_cmpstr (titles (page), CompareOperator.EQ, "Mojo,api-old,shop,shop-db,sleeper,worker");
    state.selected = 1;
    assert_cmpstr (titles (page), CompareOperator.EQ, "Mojo,api-new,redis,shop,shop-app,backend,api,web");
    state.selected = 0;

    // With nothing at all the page offers to run an image
    serve ("/containers/json?all=true", "[]");
    f.act ("refresh");
    wait_until (() => titles (page) == "", "no containers");
    var placeholder = (Granite.Placeholder) one (page, typeof (Granite.Placeholder));
    assert_cmpstr (placeholder.title, CompareOperator.EQ, "No Containers");
    var offer = (Gtk.Button) one (placeholder, typeof (Gtk.Button));
    assert_true (offer.visible);
    offer.clicked ();
    wait_until (() => find_window (typeof (RunDialog)) != null, "the run dialog");
}

void test_container_actions () {
    var page = f.page ("containers");
    var web = row_of (page, "web");

    click (web, "Stop");
    f.sent ("POST " + BASE + "/containers/web-id/stop");
    click (web, "Restart");
    f.sent ("POST " + BASE + "/containers/web-id/restart");
    web = row_of (page, "web");
    web.activate_action ("row.pause", null);
    f.sent ("POST " + BASE + "/containers/web-id/pause");
    web = row_of (page, "web");
    web.activate_action ("row.kill", null);
    f.sent ("POST " + BASE + "/containers/web-id/kill");
    settle ();
    var paused = ((Gtk.MenuButton) one (row_of (page, "sleeper"), typeof (Gtk.MenuButton))).menu_model;
    var offered = paused.get_item_link (0, "section");
    assert_cmpstr (offered.get_item_attribute_value (1, "label", null).get_string (), CompareOperator.EQ, "Resume");
    row_of (page, "sleeper").activate_action ("row.pause", null);
    f.sent ("POST " + BASE + "/containers/sleeper-id/unpause");
    click (row_of (page, "worker"), "Start");
    f.sent ("POST " + BASE + "/containers/worker-id/start");
    settle ();
    click (row_of (page, "worker"), "Restart");
    wait_until (() => server.count ("POST " + BASE + "/containers/worker-id/start") == 2, "a second start");

    settle ();
    web = row_of (page, "web");
    web.activate_action ("row.copy-id", null);
    var copied = "";
    f.window.get_clipboard ().read_text_async.begin (null, (obj, res) => {
        try {
            copied = f.window.get_clipboard ().read_text_async.end (res);
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
    });
    wait_until (() => copied == "web-id", "the clipboard");

    // The menu offers what the state allows
    var menu = ((Gtk.MenuButton) one (web, typeof (Gtk.MenuButton))).menu_model;
    assert_cmpint (menu.get_item_link (0, "section").get_n_items (), CompareOperator.EQ, 4);
    var stopped = ((Gtk.MenuButton) one (row_of (page, "worker"), typeof (Gtk.MenuButton))).menu_model;
    assert_cmpint (stopped.get_item_link (0, "section").get_n_items (), CompareOperator.EQ, 1);

    // Removing asks first
    click (row_of (page, "web"), "Remove…");
    assert_true ("will be stopped first" in message ("Remove “web”?").secondary_text);
    answer ("Remove “web”?", Gtk.ResponseType.CANCEL);
    settle ();
    assert_cmpint (server.count ("DELETE " + BASE + "/containers/web-id"), CompareOperator.EQ, 0);
    click (row_of (page, "web"), "Remove…");
    answer ("Remove “web”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/containers/web-id?force=true");

    // A browser opens on a published port
    settle ();
    click (row_of (page, "web"), "8080→80");
    wait_until (() => "http://localhost:8080\n" in browser_opened (), "the browser");
}

void test_groups () {
    var page = f.page ("containers");

    click (row_of (page, "shop"), "Start All");
    f.sent ("POST " + BASE + "/containers/db-id/start");
    settle ();
    assert_cmpint (server.count ("POST " + BASE + "/containers/app-id/start"), CompareOperator.EQ, 0);
    click (row_of (page, "shop"), "Stop All");
    f.sent ("POST " + BASE + "/containers/app-id/stop");
    settle ();
    assert_cmpint (server.count ("POST " + BASE + "/containers/db-id/stop"), CompareOperator.EQ, 0);
    click (row_of (page, "shop"), "Restart All");
    f.sent ("POST " + BASE + "/containers/app-id/restart");
    wait_until (() => server.count ("POST " + BASE + "/containers/db-id/start") == 2, "the stopped one to start");
    settle ();
    click (row_of (page, "shop"), "Remove All…");
    answer ("Remove all containers of “shop”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/containers/app-id?");
    f.sent ("DELETE " + BASE + "/containers/db-id?");

    // A pod is changed as one
    settle ();
    click (row_of (page, "backend"), "Stop Pod");
    f.sent ("POST " + BASE + "/pods/backend/stop");
    settle ();
    click (row_of (page, "backend"), "Remove Pod…");
    answer ("Remove pod “backend”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/pods/backend?");

    // Only what an earlier run of the app left behind is removed
    settle ();
    row_of (page, "Mojo").activate_action ("group.leftovers", null);
    answer ("Remove 1 leftover container?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/containers/old-id?");
    settle ();
    assert_cmpint (server.count ("DELETE " + BASE + "/containers/redis-id"), CompareOperator.EQ, 0);
    assert_cmpint (server.count ("DELETE " + BASE + "/containers/new-id"), CompareOperator.EQ, 0);
}

/* Picks in the file chooser GTK shows when there is no portal */
void choose (File file, bool folder) {
    wait_until (() => find_window (typeof (Gtk.FileChooserDialog)) != null, "the file chooser");
    var chooser = (Gtk.FileChooserDialog) find_window (typeof (Gtk.FileChooserDialog));
    try {
        if (folder) {
            chooser.set_current_folder (file);
        } else {
            chooser.set_file (file);
        }
    } catch (GLib.Error e) {
        error ("%s", e.message);
    }
    wait_until (() => {
        var chosen = folder ? chooser.get_current_folder () : chooser.get_file ();
        return chosen != null && chosen.equal (file);
    }, "the choice");
    settle (500);
    chooser.response (Gtk.ResponseType.ACCEPT);
}

void test_dashboard () {
    var page = f.page ("containers");
    Aspire.remember ("Mojo", null);

    // No address yet: it is asked for, remembered and opened
    click (row_of (page, "Mojo"), "Open Dashboard");
    var dialog = message ("Dashboard for “Mojo”");
    entry_of (dialog, "https://localhost:17233").text = " https://localhost:17001 ";
    dialog.response (Gtk.ResponseType.ACCEPT);
    wait_until (() => "https://localhost:17001\n" in browser_opened (), "the dashboard");
    assert_cmpstr (Aspire.lookup ("Mojo"), CompareOperator.EQ, "https://localhost:17001");

    // The next time it opens straight away
    var opened = browser_opened ().length;
    click (row_of (page, "Mojo"), "Open Dashboard");
    wait_until (() => browser_opened ().length > opened, "the dashboard again");
    assert_null (find_window (typeof (DashboardDialog)));

    // Changing it starts from the old one; something that is no web address is not kept
    row_of (page, "Mojo").activate_action ("group.dashboard", null);
    dialog = message ("Dashboard for “Mojo”");
    var entry = entry_of (dialog, "https://localhost:17233");
    assert_cmpstr (entry.text, CompareOperator.EQ, "https://localhost:17001");
    entry.text = "file:///etc/passwd";
    dialog.response (Gtk.ResponseType.ACCEPT);
    assert_cmpstr (Aspire.lookup ("Mojo"), CompareOperator.EQ, "https://localhost:17001");

    // The app host's folder says where it is
    row_of (page, "Mojo").activate_action ("group.dashboard", null);
    dialog = message ("Dashboard for “Mojo”");
    entry = entry_of (dialog, "https://localhost:17233");
    var host = app_host ("apphost", """{"profiles":{"https":{"applicationUrl":"https://localhost:17555"}}}""");
    click (dialog, "Choose App Host Folder…");
    choose (File.new_for_path (host), true);
    wait_until (() => entry.text == "https://localhost:17555", "the address from the project");

    var empty = Path.build_filename (root, "not-an-app-host");
    DirUtils.create_with_parents (empty, 0700);
    click (dialog, "Choose App Host Folder…");
    choose (File.new_for_path (empty), true);
    answer ("No address found", Gtk.ResponseType.CLOSE);
}

/* ---- The other pages ---- */

void test_pages () {

    f.show ("pods");
    var pods = f.page ("pods");
    assert_cmpstr (titles (pods), CompareOperator.EQ, "backend,old,shaky");
    assert_true ("1 container|" in text_in (row_of (pods, "backend")));
    click (row_of (pods, "backend"), "Stop");
    f.sent ("POST " + BASE + "/pods/pod-id/stop");
    settle ();
    click (row_of (pods, "old"), "Start");
    f.sent ("POST " + BASE + "/pods/old-pod/start");
    settle ();
    click (row_of (pods, "old"), "Restart");
    f.sent ("POST " + BASE + "/pods/old-pod/restart");
    settle ();
    click (row_of (pods, "old"), "Remove…");
    answer ("Remove pod “old”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/pods/old-pod?force=true");

    f.show ("images");
    var images = f.page ("images");
    // Named ones by name, the untagged one last
    assert_cmpstr (titles (images), CompareOperator.EQ, "alpine:3,nginx:1.27,<none> (0123456789ab)");
    assert_cmpstr (row_of (images, "alpine:3").subtitle_label.label, CompareOperator.EQ, "localhost/alpine:mine");
    assert_true ("Used by 1 container|" in text_in (row_of (images, "nginx:1.27")));
    click (row_of (images, "nginx:1.27"), "Remove…");
    assert_true ("Containers use it" in message ("Remove “docker.io/library/nginx:1.27”?").secondary_text);
    answer ("Remove “docker.io/library/nginx:1.27”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/images/nginx-image?force=false");
    settle ();
    click (row_of (images, "<none> (0123456789ab)"), "Run…");
    wait_until (() => find_window (typeof (RunDialog)) != null, "the run dialog");
    var run = find_window (typeof (RunDialog));
    assert_cmpstr (entry_of (run, "docker.io/library/nginx:latest").text, CompareOperator.EQ, "0123456789abcdef");
    run.destroy ();

    f.show ("volumes");
    var volumes = f.page ("volumes");
    assert_cmpstr (titles (volumes), CompareOperator.EQ, "data,ffffffffffff");
    assert_true (Util.size (5000000) + "|Used by 2 containers|" in text_in (row_of (volumes, "data")));
    click (row_of (volumes, "data"), "Remove…");
    answer ("Remove volume “data”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/volumes/data?force=false");
    f.act ("create-volume");
    var create = message ("Create a Volume");
    var accept = find_button (create, "Create");
    assert_false (accept.sensitive);
    entry_of (create, "site-data").text = " photos ";
    assert_true (accept.sensitive);
    create.response (Gtk.ResponseType.ACCEPT);
    wait_until (() => server.body_of ("POST " + BASE + "/volumes/create") == "{\"Name\":\"photos\"}", "the volume");

    f.show ("networks");
    var networks = f.page ("networks");
    assert_cmpstr (titles (networks), CompareOperator.EQ, "backend,podman");
    assert_cmpstr (row_of (networks, "podman").subtitle_label.label, CompareOperator.EQ, "Default · Names resolve");
    assert_cmpstr (row_of (networks, "backend").subtitle_label.label, CompareOperator.EQ, "No outside access");
    // The default network cannot be removed
    assert_null (find_button (row_of (networks, "podman"), "Remove…"));
    click (row_of (networks, "backend"), "Remove…");
    answer ("Remove network “backend”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/networks/backend?force=false");
    f.act ("create-network");
    entry_of (message ("Create a Network"), "backend").text = "frontend";
    answer ("Create a Network", Gtk.ResponseType.ACCEPT);
    wait_until (() => "frontend" in server.body_of ("POST " + BASE + "/networks/create"), "the network");

    // Each place removes its own unused things, after asking
    string[,] prunes = {
        { "containers", "Remove all stopped containers?", "POST " + BASE + "/containers/prune" },
        { "images", "Remove all unused images?", "POST " + BASE + "/images/prune?all=true" },
        { "volumes", "Remove all unused volumes?", "POST " + BASE + "/volumes/prune" },
        { "networks", "Remove all unused networks?", "POST " + BASE + "/networks/prune" }
    };
    for (var i = 0; i < prunes.length[0]; i++) {
        f.show (prunes[i, 0]);
        f.act ("prune");
        assert_cmpint (server.count (prunes[i, 2]), CompareOperator.EQ, 0);
        answer (prunes[i, 1], Gtk.ResponseType.ACCEPT);
        f.sent (prunes[i, 2]);
        settle ();
    }

    // The search filters the page that is shown
    var search = (Gtk.SearchEntry) one (f.window, typeof (Gtk.SearchEntry));
    string[,] filters = {
        { "pods", "sha", "shaky" }, { "images", "nginx", "nginx:1.27" },
        { "volumes", "dat", "data" }, { "networks", "pod", "podman" }
    };
    for (var i = 0; i < filters.length[0]; i++) {
        f.show (filters[i, 0]);
        search.text = filters[i, 1];
        var shown = f.page (filters[i, 0]);
        var expected = filters[i, 2];
        wait_until (() => titles (shown) == expected, "the filter of " + filters[i, 0]);
    }

    // What the person could not do is said once
    server.accept_changes = false;
    f.show ("volumes");
    click (row_of (f.page ("volumes"), "data"), "Remove…");
    answer ("Remove volume “data”?", Gtk.ResponseType.ACCEPT);
    assert_cmpstr (message ("The volume could not be removed").secondary_text, CompareOperator.EQ, "no such container");
    f.store.report ("Another failure", new IOError.FAILED ("second"));
    assert_null (find_window (typeof (Granite.MessageDialog), "Another failure"));
    answer ("The volume could not be removed", Gtk.ResponseType.CLOSE);
    f.store.report ("Another failure", new IOError.FAILED ("second"));
    answer ("Another failure", Gtk.ResponseType.CLOSE);

    server.shut_down ();
    wait_until (() => f.shown () == "unavailable", "the notice that Podman is gone");
    assert_true ("Podman is not connected" in text_in (f.window));
}

void test_deploy () {
    f.show ("pods");
    var path = Path.build_filename (root, "shop.yaml");
    write_file (path, "kind: Pod\n");

    f.act ("deploy-kube");
    choose (File.new_for_path (path), false);
    var confirm = message ("Deploy “shop.yaml”?");
    var checks = all (confirm, typeof (Gtk.CheckButton));
    ((Gtk.CheckButton) checks[0]).active = false;
    ((Gtk.CheckButton) checks[1]).active = true;
    confirm.response (Gtk.ResponseType.ACCEPT);
    f.sent ("POST " + BASE + "/play/kube?start=false&replace=true");
    assert_cmpstr (server.body_of ("POST " + BASE + "/play/kube"), CompareOperator.EQ, "kind: Pod\n");
}

string keyring_contents () {
    uint8[] data;
    try {
        FileUtils.get_data (Environment.get_variable ("SECRET_FILE_TEST_PATH"), out data);
    } catch (FileError e) {
        return "";
    }
    return Checksum.compute_for_data (ChecksumType.SHA256, data);
}

/* Only once nothing is being written: libsecret's file backend blocks a lookup made during a write, and with it the
 * main loop the write needs to finish */
bool is_signed_in (string registry) {
    var answered = false;
    var has = false;
    Containers.Credentials.has.begin (registry, (obj, res) => {
        has = Containers.Credentials.has.end (res);
        answered = true;
    });
    wait_until (() => answered, "the keyring");
    return has;
}

void test_browse_and_sign_in () {
    f.show ("browse");
    var browse = (BrowsePage) f.page ("browse");
    var placeholder = (Granite.Placeholder) one (browse, typeof (Granite.Placeholder));
    serve ("/images/search?term=nginx&limit=25", """[{"Name":"docker.io/someone/nginx","Stars":3},
        {"Name":"docker.io/library/nginx","Stars":900,"Official":"[OK]","Description":"A web server"}]""");
    var search = (Gtk.SearchEntry) one (f.window, typeof (Gtk.SearchEntry));

    search.text = "nginx";
    wait_until (() => titles (browse) == "docker.io/library/nginx,docker.io/someone/nginx", "the results");
    var official = text_in (row_of (browse, "docker.io/library/nginx"));
    assert_true ("★ 900|" in official);
    assert_true ("Official|" in official);
    assert_false (row_of (browse, "docker.io/someone/nginx").subtitle_label.visible);

    click (row_of (browse, "docker.io/library/nginx"), "Run…");
    wait_until (() => find_window (typeof (RunDialog)) != null, "the run dialog");
    find_window (typeof (RunDialog)).destroy ();

    search.text = "n";
    wait_until (() => titles (browse) == "", "one letter searches nothing");
    assert_cmpstr (placeholder.title, CompareOperator.EQ, "Find an Image");
    search.text = "unanswered";
    wait_until (() => placeholder.title == "The Search Failed", "the failure");
    assert_cmpstr (placeholder.description, CompareOperator.EQ, "no such container");

    // Sign in, pull with the account, sign out
    click (browse, "Sign In to a Registry…");
    wait_until (() => find_window (typeof (SignInDialog)) != null, "the sign-in dialog");
    var dialog = (Granite.Dialog) find_window (typeof (SignInDialog));
    var sign_in = find_button (dialog, "Sign In");
    var entries = all (dialog, typeof (Gtk.Entry));
    var password = (Gtk.PasswordEntry) one (dialog, typeof (Gtk.PasswordEntry));
    assert_false (sign_in.sensitive);
    ((Gtk.Entry) entries[1]).text = "tester";
    password.text = "not-a-real-password";
    assert_true (sign_in.sensitive);
    dialog.response (Gtk.ResponseType.ACCEPT);
    wait_until (() => find_window (typeof (SignInDialog)) == null, "the sign-in to be saved");

    server.answers["POST " + BASE + "/images/pull?reference=docker.io%2Flibrary%2Fbusybox"] =
        open_stream () + "{\"stream\":\"Copying blob\\n\"}\n";
    f.act ("pull-image");
    f.show ("images");
    entry_of (message ("Pull an Image"), "docker.io/library/nginx:latest").text = "busybox";
    answer ("Pull an Image", Gtk.ResponseType.ACCEPT);
    f.sent ("POST " + BASE + "/images/pull?reference=docker.io%2Flibrary%2Fbusybox");
    wait_until (() => find_window (typeof (PullDialog)) == null, "the pull to end");
    string header = "";
    foreach (var line in server.last_headers.split ("\n")) {
        if (line.has_prefix ("X-Registry-Auth: ")) {
            header = line.substring (17);
        }
    }
    // Later requests (the refresh) carry none, so look at it through the keyring as well
    string? stored = null;
    var looked = false;
    Containers.Credentials.auth_header.begin ("docker.io", (obj, res) => {
        stored = Containers.Credentials.auth_header.end (res);
        looked = true;
    });
    wait_until (() => looked, "the keyring");
    var account = Podman.Jx.parse_object ((string) Containers.Util.terminated (new Bytes (Base64.decode (stored))).get_data ());
    assert_cmpstr (account.get_string_member ("username"), CompareOperator.EQ, "tester");
    assert_cmpstr (account.get_string_member ("serveraddress"), CompareOperator.EQ, "docker.io");
    assert_true (header == "" || header == stored);

    var saved = keyring_contents ();
    f.act ("sign-in");
    wait_until (() => find_window (typeof (SignInDialog)) != null, "the dialog again");
    ((Granite.Dialog) find_window (typeof (SignInDialog))).response (Gtk.ResponseType.REJECT);
    wait_until (() => keyring_contents () != saved, "the sign-in to be forgotten");
    settle (500);
    assert_false (is_signed_in ("docker.io"));

    f.act ("sign-in");
    ((Granite.Dialog) find_window (typeof (SignInDialog))).response (Gtk.ResponseType.CANCEL);
    assert_null (find_window (typeof (SignInDialog)));

    // A pull that fails is reported
    server.accept_changes = false;
    f.act ("pull-image");
    entry_of (message ("Pull an Image"), "docker.io/library/nginx:latest").text = "absent";
    answer ("Pull an Image", Gtk.ResponseType.ACCEPT);
    assert_cmpstr (message ("“absent” could not be pulled").secondary_text, CompareOperator.EQ, "no such container");
}

/* ---- One container ---- */

uint8[] frame (string text) {
    var bytes = new ByteArray ();
    bytes.append ({ 1, 0, 0, 0, 0, 0, 0, (uint8) text.length });
    bytes.append (text.data);
    return bytes.data[0:bytes.len];
}

void serve_logs (string follow, string timestamps, string text) {
    var bytes = new ByteArray ();
    bytes.append (open_stream ().data);
    foreach (var line in text.split ("\n")) {
        if (line != "") {
            bytes.append (frame (line + "\n"));
        }
    }
    var key = "GET " + BASE + "/containers/web-id/logs?stdout=true&stderr=true&follow=" + follow +
              "&tail=1000&timestamps=" + timestamps;
    server.answers.set_bytes (key, ByteArray.free_to_bytes ((owned) bytes));
}

string output_of (Gtk.TextView view) {
    Gtk.TextIter start, end;
    view.buffer.get_bounds (out start, out end);
    return view.buffer.get_text (start, end, false);
}

/* The header offers what belongs to the containers list */
void assert_containers_header (Fixture f) {
    assert_nonnull (find_button (f.window, "Run Image…"));
    assert_null (find_button (f.window, "Sign In…"));
    assert_true (((Gtk.DropDown) one (f.window, typeof (Gtk.DropDown))).visible);
}

void test_container_page () {
    serve ("/containers/web-id/json", """{"Id":"web-id","ImageName":"nginx","Created":"yesterday",
        "Config":{"Cmd":["nginx","-g"],"WorkingDir":"/srv","User":"","Env":["MODE=prod","EMPTY=","BARE"],"Tty":false},
        "HostConfig":{"RestartPolicy":{"Name":"always"}},
        "Mounts":[{"Destination":"/data","Source":"/v/data","Type":"volume"}],
        "NetworkSettings":{"Networks":{"podman":{"IPAddress":"10.88.0.5"}}}}""");
    serve_logs ("true", "false", "started\nready");
    serve_logs ("true", "true", "10:00 started");

    var list = (Gtk.ListBox) one (f.page ("containers"), typeof (Gtk.ListBox));
    list.row_activated (row_of (f.page ("containers"), "web"));
    wait_until (() => f.shown () == "detail", "the container's page");
    var detail = f.stack_with ("unavailable").get_child_by_name ("detail");
    var view = (Gtk.TextView) one (detail, typeof (Gtk.TextView));
    wait_until (() => output_of (view) == "started\nready\n", "the log");
    assert_true ("web|Up 1 hour (healthy) · web:latest|" in text_in (detail));

    var filter = (Gtk.SearchEntry) one (detail, typeof (Gtk.SearchEntry));
    filter.text = "READY";
    wait_until (() => output_of (view) == "ready\n", "the filter");
    filter.text = "";
    wait_until (() => output_of (view) == "started\nready\n", "all lines");
    click (detail, "Copy all");
    var copied = "";
    view.get_clipboard ().read_text_async.begin (null, (obj, res) => {
        try {
            copied = view.get_clipboard ().read_text_async.end (res);
        } catch (GLib.Error e) {
            error ("%s", e.message);
        }
    });
    wait_until (() => copied == "started\nready\n", "the clipboard");
    click (detail, "Clear");
    assert_cmpstr (output_of (view), CompareOperator.EQ, "");
    foreach (var toggle in all (detail, typeof (Gtk.ToggleButton))) {
        if (((Gtk.ToggleButton) toggle).tooltip_text == "Show times") {
            ((Gtk.ToggleButton) toggle).active = true;
        }
    }
    wait_until (() => output_of (view) == "10:00 started\n", "the log with times");

    // Inspect
    var tabs = f.stack_with ("inspect");
    tabs.visible_child_name = "inspect";
    var words = text_in (tabs.get_child_by_name ("inspect"));
    assert_true ("Command|nginx -g|Working folder|/srv|Restarts|always|" in words);
    assert_true ("53→53/udp|" in words);
    assert_true ("/data|/v/data (volume)|" in words);
    assert_true ("podman|10.88.0.5|" in words);
    assert_true ("MODE|prod|" in words);
    // Blank answers get no row
    assert_false ("BARE|" in words);
    assert_false ("User|" in words);

    // Stats
    var STATS = "GET " + BASE + "/containers/stats?containers=web-id&stream=true";
    server.answers[STATS] = open_stream () +
        "{\"Stats\":[{\"CPU\":10,\"MemUsage\":1000000,\"MemLimit\":4000000,\"PIDs\":3}]}\n";
    server.held.add (STATS);
    tabs.visible_child_name = "stats";
    var stats = tabs.get_child_by_name ("stats");
    wait_until (() => "10.0%|" in text_in (stats), "the load");
    server.push (STATS, "{\"Stats\":[{\"CPU\":25.5,\"MemUsage\":2000000,\"BlockInput\":1000,\"PIDs\":4}]}\n");
    wait_until (() => "25.5%|" in text_in (stats), "the next sample");
    words = text_in (stats);
    assert_true (Util.size (2000000) + "|" in words);
    assert_true ("%s / %s|".printf (Util.size (1000), Util.size (0)) in words);
    // The graphs draw what they were given
    settle (300);

    // Console: the relay runs in the terminal and reports how the command ended
    var bytes = new ByteArray ();
    bytes.append ("HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\nshell$ ".data);
    server.answers.set_bytes ("POST " + BASE + "/exec/exec1/start", ByteArray.free_to_bytes ((owned) bytes));
    server.answers["POST " + BASE + "/containers/web-id/exec"] = FakeServer.ok_json ("{\"Id\":\"exec1\"}");
    serve ("/exec/exec1/json", "{\"ExitCode\":3}");
    tabs.visible_child_name = "console";
    f.sent ("POST " + BASE + "/exec/exec1/start");
    f.sent ("POST " + BASE + "/exec/exec1/resize?w=");
    var created = server.body_of ("POST " + BASE + "/containers/web-id/exec");
    assert_true ("\"Tty\":true" in created);
    assert_true ("TERM=" in created);
    // Podman hangs up: the relay asks for the exit code and ends with it
    var console = tabs.get_child_by_name ("console");
    server.hang_up ();
    wait_until (() => "The shell ended with code 3." in text_in (console), "the shell to end", 30);
    click (console, "Open Shell Again");
    // The size is sent once the session is open
    wait_until (() => server.count ("POST " + BASE + "/exec/exec1/resize?w=") == 2, "a new shell");
    server.hang_up ();
    wait_until (() => server.count ("GET " + BASE + "/exec/exec1/json") == 2, "the second shell to end", 30);
    settle (500);

    // The buttons of the page
    click (detail, "Restart");
    f.sent ("POST " + BASE + "/containers/web-id/restart");
    click (detail, "Stop");
    f.sent ("POST " + BASE + "/containers/web-id/stop");
    click (detail, "Remove…");
    answer ("Remove “web”?", Gtk.ResponseType.ACCEPT);
    f.sent ("DELETE " + BASE + "/containers/web-id?force=true");

    // It stops: the console and statistics say so, and the log is what it printed
    serve_logs ("false", "true", "bye");
    serve ("/containers/json?all=true", "[" + container_json ("web-id", "web", "exited") + "]");
    f.act ("refresh");
    wait_until (() => find_button (detail, "Start") != null, "the stopped state");
    assert_cmpstr (((Gtk.Stack) one (console, typeof (Gtk.Stack))).visible_child_name, CompareOperator.EQ, "idle");
    tabs.visible_child_name = "stats";
    assert_cmpstr (((Gtk.Stack) one (stats, typeof (Gtk.Stack))).visible_child_name, CompareOperator.EQ, "idle");
    tabs.visible_child_name = "logs";
    wait_until (() => "The container is not running. This is what it printed." in text_in (detail), "the note");
    click (detail, "Start");
    f.sent ("POST " + BASE + "/containers/web-id/start");
    click (detail, "Restart");
    wait_until (() => server.count ("POST " + BASE + "/containers/web-id/start") == 2, "restart to start it");
    tabs.visible_child_name = "inspect";

    // It is removed: back to the list
    serve ("/containers/json?all=true", "[]");
    f.act ("refresh");
    wait_until (() => f.shown () == "pages", "the list again");
    assert_containers_header (f);

    // One that cannot be read says so
    f.window.open_container (new Podman.Container () { id = "nope", name = "nope", state = "exited" }, "logs");
    message ("The container could not be read");
    f.act ("back");
    assert_cmpstr (f.shown (), CompareOperator.EQ, "pages");
    assert_containers_header (f);
}

/* ---- Running an image ---- */

void test_run_dialog () {
    f.act ("run-image");
    var dialog = (RunDialog) find_window (typeof (RunDialog));
    var run = find_button (dialog, "Run");
    assert_false (run.sensitive);
    var image = entry_of (dialog, "docker.io/library/nginx:latest");
    image.text = "nginx:1.27";
    assert_true (run.sensitive);
    entry_of (dialog, "Optional: Podman picks a name").text = "site";
    var expander = (Gtk.Expander) one (dialog, typeof (Gtk.Expander));
    expander.expanded = true;
    entry_of (dialog, "Leave empty for the image’s own").text = "sh -c 'echo hi'";
    var advanced = (Gtk.Grid) expander.child;
    ((Gtk.Entry) advanced.get_child_at (1, 1)).text = "www";
    ((Gtk.Entry) advanced.get_child_at (1, 2)).text = "/srv";
    ((Gtk.SpinButton) advanced.get_child_at (1, 3)).value = 256;
    ((Gtk.CheckButton) advanced.get_child_at (1, 4)).active = true;
    var dropdowns = all (dialog, typeof (Gtk.DropDown));
    ((Gtk.DropDown) dropdowns[0]).selected = 3;
    ((Gtk.DropDown) dropdowns[1]).selected = 2;

    var lists = all (dialog, typeof (PairList));
    var ports = (PairList) lists[0];
    ports.add_row ("8080", "80");
    ports.add_row ("", "443");
    ports.add_row ("9000", "");
    ports.add_row ();
    var volumes = (PairList) lists[1];
    volumes.add_row ("", "/data");
    var folder = Path.build_filename (root, "site-files");
    DirUtils.create_with_parents (folder, 0700);
    click (volumes, "Choose a folder");
    choose (File.new_for_path (folder), true);
    wait_until (() => volumes.values ()[0, 0] == folder, "the folder in the row");
    volumes.add_row ("cache", "/cache");
    var env = (PairList) lists[2];
    env.add_row ("A", "1");
    env.add_row ("gone", "gone");
    var removes = all (env, typeof (Gtk.Button));
    // The last row's remove button comes just before "Add a Variable"
    ((Gtk.Button) removes[removes.length - 2]).clicked ();
    assert_cmpint (env.values ().length[0], CompareOperator.EQ, 1);
    assert_cmpint (ports.values ().length[0], CompareOperator.EQ, 3);

    server.answers["POST " + BASE + "/containers/create"] = FakeServer.ok_json ("{\"Id\":\"made\"}");
    dialog.response (Gtk.ResponseType.ACCEPT);
    f.sent ("POST " + BASE + "/containers/made/start");
    wait_until (() => "“site” is running" == ((Granite.Toast) one (f.window, typeof (Granite.Toast))).title, "the toast");

    var spec = Podman.Jx.parse_object (server.body_of ("POST " + BASE + "/containers/create"));
    assert_cmpstr (spec.get_string_member ("image"), CompareOperator.EQ, "docker.io/library/nginx:1.27");
    assert_cmpstr (spec.get_string_member ("name"), CompareOperator.EQ, "site");
    assert_cmpstr (string.joinv ("/", Podman.Jx.strings (spec, "command")), CompareOperator.EQ, "sh/-c/echo hi");
    assert_cmpstr (spec.get_string_member ("user"), CompareOperator.EQ, "www");
    assert_cmpstr (spec.get_string_member ("work_dir"), CompareOperator.EQ, "/srv");
    assert_cmpstr (spec.get_string_member ("restart_policy"), CompareOperator.EQ, "unless-stopped");
    assert_true (spec.get_boolean_member ("remove"));
    var mapped = spec.get_array_member ("portmappings");
    assert_cmpuint (mapped.get_length (), CompareOperator.EQ, 3);
    assert_true (mapped.get_object_element (0).get_int_member ("host_port") == 8080);
    assert_true (mapped.get_object_element (0).get_int_member ("container_port") == 80);
    // A side left empty is the same as the other
    assert_true (mapped.get_object_element (1).get_int_member ("host_port") == 443);
    assert_true (mapped.get_object_element (2).get_int_member ("container_port") == 9000);
    assert_cmpstr (spec.get_object_member ("env").get_string_member ("A"), CompareOperator.EQ, "1");
    var mount = spec.get_array_member ("mounts").get_object_element (0);
    assert_cmpstr (mount.get_string_member ("source"), CompareOperator.EQ, folder);
    assert_cmpstr (mount.get_string_member ("destination"), CompareOperator.EQ, "/data");
    var volume = spec.get_array_member ("volumes").get_object_element (0);
    assert_cmpstr (volume.get_string_member ("Name"), CompareOperator.EQ, "cache");
    assert_true (spec.get_object_member ("Networks").has_member ("backend"));
    assert_true (spec.get_object_member ("resource_limits").get_object_member ("memory").get_int_member ("limit")
                 == 256 * 1048576);

    // A refusal keeps the dialog, to try again; a command with an open quote is split at spaces
    f.act ("run-image");
    dialog = (RunDialog) find_window (typeof (RunDialog));
    entry_of (dialog, "docker.io/library/nginx:latest").text = "nginx:1.27";
    ((Gtk.Expander) one (dialog, typeof (Gtk.Expander))).expanded = true;
    entry_of (dialog, "Leave empty for the image’s own").text = "echo 'open";
    server.answers["POST " + BASE + "/containers/create"] =
        "HTTP/1.1 500 Oops\r\nContent-Length: 18\r\n\r\n{\"message\":\"nope\"}";
    dialog.response (Gtk.ResponseType.ACCEPT);
    assert_cmpstr (message ("The container could not be started").secondary_text, CompareOperator.EQ, "nope");
    assert_true (dialog.visible);
    assert_true (find_button (dialog, "Run").sensitive);
    spec = Podman.Jx.parse_object (server.body_of ("POST " + BASE + "/containers/create"));
    assert_cmpstr (string.joinv ("/", Podman.Jx.strings (spec, "command")), CompareOperator.EQ, "echo/'open");
    answer ("The container could not be started", Gtk.ResponseType.CLOSE);
    dialog.response (Gtk.ResponseType.CANCEL);
    assert_null (find_window (typeof (RunDialog)));

    // An image that cannot be pulled creates nothing
    server.accept_changes = false;
    var created = server.count ("POST " + BASE + "/containers/create");
    f.act ("run-image");
    dialog = (RunDialog) find_window (typeof (RunDialog));
    entry_of (dialog, "docker.io/library/nginx:latest").text = "absent";
    dialog.response (Gtk.ResponseType.ACCEPT);
    message ("“absent” could not be pulled");
    wait_until (() => find_window (typeof (RunDialog)) == null, "the dialog to close");
    assert_cmpint (server.count ("POST " + BASE + "/containers/create"), CompareOperator.EQ, created);
}

/* The application itself, as the off-screen screenshots drive it */
void test_application () {
    var shots = Path.build_filename (root, "shots");
    Environment.set_variable ("CONTAINERS_SCREENSHOT", shots, true);
    Environment.set_variable ("CONTAINERS_STEPS", "containers,search:ng,container:web:inspect,run-test", true);
    Environment.set_variable ("CONTAINERS_WAIT", "1200", true);
    serve ("/containers/web-id/json", "{\"Id\":\"web-id\",\"NetworkSettings\":{}}");
    server.answers["POST " + BASE + "/containers/create"] = FakeServer.ok_json ("{\"Id\":\"made\"}");
    server.answers["POST " + BASE + "/images/pull?reference=docker.io%2Flibrary%2Fnginx%3Aalpine"] = open_stream ();

    var application = new Containers.Application ();
    assert_cmpint (application.run ({ "containers" }), CompareOperator.EQ, 0);

    foreach (var name in new string[] { "containers", "search-ng", "container-web-inspect", "run-test" }) {
        assert_true (FileUtils.test (Path.build_filename (shots, name + ".png"), FileTest.EXISTS));
    }
    assert_cmpstr (string.joinv (",", application.get_accels_for_action ("win.refresh")), CompareOperator.EQ,
                   "<Control>r,F5");
    var spec = Podman.Jx.parse_object (server.body_of ("POST " + BASE + "/containers/create"));
    assert_cmpstr (spec.get_string_member ("name"), CompareOperator.EQ, "containers-test-run");
    assert_cmpstr (spec.get_object_member ("env").get_string_member ("GREETING"), CompareOperator.EQ, "hello");
}

int main (string[] args) {
    // The console runs this program inside its terminal, as main.vala does
    if (args.length > 2 && args[1] == "--exec-bridge") {
        return Podman.ExecBridge.run_blocking (args[2], args[3:args.length]);
    }

    try {
        root = DirUtils.make_tmp ("containers-ui-XXXXXX");
    } catch (FileError e) {
        error ("%s", e.message);
    }
    socket_path = Path.build_filename (root, "podman.sock");
    browser_log = Path.build_filename (root, "browser.log");
    Environment.set_variable ("CONTAINERS_PODMAN_SOCKET", socket_path, true);
    Environment.set_variable ("HOME", root, true);
    Environment.set_variable ("XDG_CONFIG_HOME", root + "/config", true);
    Environment.set_variable ("XDG_DATA_HOME", root + "/data", true);
    Environment.set_variable ("XDG_CACHE_HOME", root + "/cache", true);
    Environment.set_variable ("GSETTINGS_BACKEND", "memory", true);
    Environment.set_variable ("SECRET_BACKEND", "file", true);
    Environment.set_variable ("SECRET_FILE_TEST_PATH", root + "/keyring", true);
    Environment.set_variable ("SECRET_FILE_TEST_PASSWORD", "test-only", true);
    Environment.set_variable ("GDK_DEBUG", "no-portals", true);
    Environment.set_variable ("GTK_A11Y", "none", true);
    Environment.unset_variable ("CONTAINERS_SCREENSHOT");

    // The only web browser this run knows writes the address down
    write_file (root + "/data/applications/test-browser.desktop",
                "[Desktop Entry]\nType=Application\nName=Test Browser\n" +
                "Exec=/bin/sh -c \"echo \\\\\"\\\\$1\\\\\" >> " + browser_log + "\" sh %u\n" +
                "MimeType=x-scheme-handler/http;x-scheme-handler/https;\n");
    write_file (root + "/config/mimeapps.list", "[Default Applications]\n" +
                "x-scheme-handler/http=test-browser.desktop\nx-scheme-handler/https=test-browser.desktop\n");

    // A session bus of its own, so nothing reaches the desktop's services. Starting one drops DISPLAY.
    var display = Environment.get_variable ("DISPLAY");
    var wayland = Environment.get_variable ("WAYLAND_DISPLAY");
    if (display == null && wayland == null) {
        print ("No display\n");
        return 77;
    }
    bus = new TestDBus (TestDBusFlags.NONE);
    bus.up ();
    if (display != null) {
        Environment.set_variable ("DISPLAY", display, true);
    }
    if (!Gtk.init_check ()) {
        print ("No display\n");
        bus.stop ();
        return 77;
    }
    Test.init (ref args);
    // The private bus has no portal, which Granite only warns about. Criticals still fail.
    Log.set_always_fatal (LogLevelFlags.LEVEL_ERROR | LogLevelFlags.LEVEL_CRITICAL);
    Granite.init ();

    Test.add_func ("/words", test_words);
    Test.add_func ("/aspire/addresses", test_aspire_addresses);
    cases = new GenericArray<Case> ();
    var window_suite = new TestSuite ("window");
    add (window_suite, "lists", test_window_lists);
    add (window_suite, "container-actions", test_container_actions);
    add (window_suite, "groups", test_groups);
    add (window_suite, "dashboard", test_dashboard);
    add (window_suite, "pages", test_pages);
    add (window_suite, "deploy", test_deploy);
    add (window_suite, "browse-and-sign-in", test_browse_and_sign_in);
    add (window_suite, "container", test_container_page);
    add (window_suite, "run", test_run_dialog);
    TestSuite.get_root ().add_suite ((owned) window_suite);
    var podman = new TestSuite ("podman");
    add (podman, "store", test_store, false);
    add (podman, "application", test_application, false);
    TestSuite.get_root ().add_suite ((owned) podman);
    var result = Test.run ();
    bus.stop ();
    try {
        new Subprocess (SubprocessFlags.NONE, "rm", "-rf", root).wait_check ();
    } catch (GLib.Error e) {
        warning (e.message);
    }
    return result;
}
