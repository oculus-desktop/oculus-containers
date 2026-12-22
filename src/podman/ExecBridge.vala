/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop
 */

/* The console of a container. The terminal widget runs this program (as "--exec-bridge <container> [command]")
 * on its own pty; the program starts an exec in the container over Podman's API socket and relays bytes both ways.
 * That gives a full terminal without a podman binary in the sandbox. */
namespace Podman {
    public class ExecBridge : Object {
        private Client client = new Client ();
        private string exec_id = "";
        private Upgraded? session = null;
        private bool tty;
        private Posix.termios saved_mode;
        private bool raw = false;
        private bool input_open = true;

        /* Runs to the end of the command and returns its exit code (125 when Podman could not be reached) */
        public static int run_blocking (string container, string[] command) {
            var bridge = new ExecBridge ();
            var loop = new MainLoop ();
            var code = 125;
            bridge.relay.begin (container, command, (obj, res) => {
                try {
                    code = bridge.relay.end (res);
                } catch (GLib.Error e) {
                    bridge.restore_terminal ();
                    stderr.printf ("%s\r\n", e.message);
                }
                loop.quit ();
            });
            loop.run ();
            bridge.restore_terminal ();
            return code;
        }

        private async int relay (string container, string[] command) throws GLib.Error {
            tty = Posix.isatty (1);
            string[] env = {};
            if (tty) {
                env = { "TERM=" + (Environment.get_variable ("TERM") ?? "xterm-256color"),
                        "COLORTERM=truecolor" };
            }
            exec_id = yield client.exec_create (container, command, tty, env);
            session = yield client.exec_start (exec_id, tty);
            if (tty) {
                enter_raw_mode ();
                yield send_size ();
                Unix.signal_add (Posix.Signal.WINCH, () => {
                    send_size.begin ();
                    return Source.CONTINUE;
                });
            }
            pump_input.begin ();

            var decoder = new FrameDecoder ();
            while (true) {
                var chunk = yield session.input.read_some (65536);
                if (chunk.length == 0) {
                    break;
                }
                if (tty) {
                    write_all (1, chunk);
                } else {
                    decoder.push (chunk, (stream, payload) => write_all (stream == FrameDecoder.STDERR ? 2 : 1, payload));
                }
            }
            try {
                session.connection.close ();
            } catch (GLib.Error e) {
                // Podman already hung up
            }
            return yield client.exec_exit_code (exec_id);
        }

        /* Whatever is typed or piped in goes to the command */
        private async void pump_input () {
            var stdin_stream = new UnixInputStream (0, false);
            try {
                while (true) {
                    var chunk = yield stdin_stream.read_bytes_async (4096);
                    if (chunk.length == 0) {
                        break;
                    }
                    yield session.write (chunk);
                }
                // End of a pipe: the command sees end of input; a terminal never ends
                session.connection.socket.shutdown (false, true);
            } catch (GLib.Error e) {
                // The session is over
            }
        }

        private async void send_size () {
            Linux.winsize size;
            if (Posix.ioctl (1, Linux.Termios.TIOCGWINSZ, out size) != 0 || size.ws_col == 0) {
                return;
            }
            try {
                yield client.exec_resize (exec_id, size.ws_col, size.ws_row);
            } catch (GLib.Error e) {
                // The command ended while the window was resized
            }
        }

        private static void write_all (int fd, Bytes data) {
            unowned uint8[] bytes = data.get_data ();
            var done = 0;
            while (done < bytes.length) {
                var n = Posix.write (fd, (uint8*) bytes + done, bytes.length - done);
                if (n < 0) {
                    if (errno == Posix.EINTR || errno == Posix.EAGAIN) {
                        continue;
                    }
                    return;
                }
                done += (int) n;
            }
        }

        private void enter_raw_mode () {
            if (!Posix.isatty (0) || Posix.tcgetattr (0, out saved_mode) != 0) {
                return;
            }
            var mode = saved_mode;
            Posix.cfmakeraw (ref mode);
            Posix.tcsetattr (0, Posix.TCSANOW, mode);
            raw = true;
        }

        private void restore_terminal () {
            if (raw) {
                Posix.tcsetattr (0, Posix.TCSANOW, saved_mode);
                raw = false;
            }
        }
    }
}
