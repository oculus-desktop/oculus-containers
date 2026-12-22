/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

public static int main (string[] args) {
    // The console of a container runs this program inside its terminal: no window, only the relay
    if (args.length > 2 && args[1] == "--exec-bridge") {
        return Podman.ExecBridge.run_blocking (args[2], args[3:args.length]);
    }

    Intl.setlocale (LocaleCategory.ALL, "");
    Intl.bindtextdomain (Config.GETTEXT_PACKAGE, Config.LOCALEDIR);
    Intl.bind_textdomain_codeset (Config.GETTEXT_PACKAGE, "UTF-8");
    Intl.textdomain (Config.GETTEXT_PACKAGE);
    return new Containers.Application ().run (args);
}
