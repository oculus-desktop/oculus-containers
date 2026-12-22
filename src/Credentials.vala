/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Registry sign-ins live in the Secret Service, never in a file of ours */
namespace Containers.Credentials {
    private const string SCHEMA_NAME = "com.oculusdesktop.containers.Registry";

    private Secret.Schema schema () {
        return new Secret.Schema (SCHEMA_NAME, Secret.SchemaFlags.NONE, "registry", Secret.SchemaAttributeType.STRING);
    }

    public async void save (string registry, string username, string password) throws GLib.Error {
        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("username").add_string_value (username);
        builder.set_member_name ("password").add_string_value (password);
        builder.set_member_name ("serveraddress").add_string_value (registry);
        builder.end_object ();
        var generator = new Json.Generator () { root = builder.get_root () };
        yield Secret.password_store (schema (), Secret.COLLECTION_DEFAULT, _("Registry sign-in for %s").printf (registry),
                                     generator.to_data (null), null, "registry", registry);
    }

    public async void forget (string registry) throws GLib.Error {
        yield Secret.password_clear (schema (), null, "registry", registry);
    }

    public async bool has (string registry) {
        try {
            return (yield Secret.password_lookup (schema (), null, "registry", registry)) != null;
        } catch (GLib.Error e) {
            return false;
        }
    }

    /* The X-Registry-Auth value (base64 of the sign-in as JSON) for a registry, or null when not signed in */
    public async string? auth_header (string registry) {
        try {
            var stored = yield Secret.password_lookup (schema (), null, "registry", registry);
            return stored != null ? Base64.encode (stored.data) : null;
        } catch (GLib.Error e) {
            // No Secret Service: pulls of public images still work
            return null;
        }
    }
}
