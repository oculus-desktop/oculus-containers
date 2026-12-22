podman_core = static_library(
    'podman-core',
    'Http.vala',
    'Models.vala',
    'Client.vala',
    'ExecBridge.vala',
    dependencies: core_deps
)

core_dep = declare_dependency(
    link_with: podman_core,
    include_directories: include_directories('.'),
    dependencies: core_deps
)
