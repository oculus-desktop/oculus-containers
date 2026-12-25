project(
    'com.oculusdesktop.containers',
    'vala', 'c',
    version: '27.0',
    license: 'GPL-3.0-or-later',
    meson_version: '>= 1.1'
)

app_id = meson.project_name()

i18n = import('i18n')
gnome = import('gnome')
valac = meson.get_compiler('vala')

add_project_arguments(
    '-D_GNU_SOURCE',
    '-DGETTEXT_PACKAGE="@0@"'.format(app_id),
    '-DG_LOG_DOMAIN="containers"',
    language: 'c'
)

# What the Podman client needs: nothing graphical
core_deps = [
    dependency('glib-2.0', version: '>= 2.80'),
    dependency('gobject-2.0'),
    dependency('gio-2.0'),
    dependency('gio-unix-2.0'),
    dependency('json-glib-1.0'),
    valac.find_library('posix'),
    valac.find_library('linux')
]

subdir('src/podman')

if get_option('app')
    subdir('data')
    subdir('src')
    subdir('po')

    gnome.post_install(gtk_update_icon_cache: true, update_desktop_database: true)
endif

# After src, whose library the window's test links
subdir('tests')
