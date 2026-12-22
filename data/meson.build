install_data(app_id + '.desktop', install_dir: get_option('datadir') / 'applications')
install_data(app_id + '.metainfo.xml', install_dir: get_option('datadir') / 'metainfo')

foreach size : ['16', '24', '32', '48', '64', '128']
    install_data(
        'icons' / size + '.svg',
        rename: app_id + '.svg',
        install_dir: get_option('datadir') / 'icons' / 'hicolor' / '@0@x@0@'.format(size) / 'apps'
    )
endforeach

desktop_file_validate = find_program('desktop-file-validate', required: false)
if desktop_file_validate.found()
    test('desktop file', desktop_file_validate, args: files(app_id + '.desktop'))
endif

appstreamcli = find_program('appstreamcli', required: false)
if appstreamcli.found()
    test('metainfo', appstreamcli, args: ['validate', '--no-net', files(app_id + '.metainfo.xml')])
endif

# The icon for an image in the lists: the icon theme has no container image
install_data('icons/image/image.svg', rename: app_id + '.image.svg',
             install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'scalable' / 'apps')
install_data('icons/image/image-symbolic.svg', rename: app_id + '.image-symbolic.svg',
             install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'symbolic' / 'apps')
