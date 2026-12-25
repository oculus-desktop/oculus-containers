# Everything but main(), so the tests can drive the window
app_deps = [
        core_dep,
        dependency('gtk4', version: '>= 4.14'),
        dependency('granite-9'),
        dependency('libsecret-1'),
        dependency('ghostty-gtk-1', version: '>= 0.1.0')
]

app_lib = static_library(
    'containers-app',
    'Application.vala',
    'Aspire.vala',
    'BrowsePage.vala',
    'ContainerPage.vala',
    'ConsoleView.vala',
    'ContainersPage.vala',
    'Credentials.vala',
    'Dialogs.vala',
    'ImagesPage.vala',
    'ListPage.vala',
    'LogView.vala',
    'MainWindow.vala',
    'NetworksPage.vala',
    'PairList.vala',
    'PodsPage.vala',
    'RunDialog.vala',
    'SignInDialog.vala',
    'Sparkline.vala',
    'StatsView.vala',
    'Store.vala',
    'Util.vala',
    'VolumesPage.vala',
    dependencies: app_deps
)

app_dep = declare_dependency(
    link_with: app_lib,
    include_directories: include_directories('.'),
    dependencies: app_deps
)

executable(
    app_id,
    'main.vala',
    dependencies: app_dep,
    vala_args: ['--pkg', 'config', '--vapidir', meson.project_source_root() / 'vapi'],
    c_args: ['-DPKGDATADIR="@0@"'.format(get_option('prefix') / get_option('datadir') / app_id),
             '-DLOCALEDIR="@0@"'.format(get_option('prefix') / get_option('localedir'))],
    install: true
)
