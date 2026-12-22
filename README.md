# Containers

The container manager of Oculus Desktop: see, start and stop your Podman containers, pods, images, volumes and
networks, read logs and live resource use, open a terminal inside a container, run an image, deploy Kubernetes YAML
and search registries. It is not affiliated with or endorsed by the Podman project.

```
Containers (Flatpak) ── HTTP over $XDG_RUNTIME_DIR/podman/podman.sock ──> your rootless Podman
```

It talks only to your own rootless Podman through the libpod REST API: there is no host helper, and root containers
are not shown. The user's `podman.socket` is enabled by the OS image. The console runs a hidden mode of this program
(`--exec-bridge`) inside a libghostty-gtk terminal, so it needs no `podman` binary and no access to the host.
Compose projects are shown as groups (by the `com.docker.compose.project` label); run `podman compose up` in a
terminal to create one, because the API has no compose endpoint.

## Building

    flatpak-builder --force-clean build-flatpak com.oculusdesktop.containers.yml

The client and its tests need no GTK:

    meson setup build --prefix=/usr -Dapp=false
    meson test -C build

The icons are generated: `python3 -I tools/make-icons.py data/icons`.

## Aspire

Containers started by Aspire are grouped by app, with a button to open the app's dashboard (choose the app host project folder once so its
address can be read) and an action to remove what earlier runs left behind. The dashboard asks for the login token the app host prints.
