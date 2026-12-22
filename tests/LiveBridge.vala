/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* Not a test: runs the exec bridge by hand against the real Podman, for trying it in a terminal or a pipe.
 * Usage: live-bridge <container> <command> [args...] */
int main (string[] args) {
    if (args.length < 3) {
        stderr.printf ("Usage: live-bridge <container> <command> [args...]\n");
        return 2;
    }
    return Podman.ExecBridge.run_blocking (args[1], args[2:args.length]);
}
