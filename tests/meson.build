core_test = executable('core-test', 'CoreTest.vala', 'FakeServer.vala', dependencies: core_dep)
test('core', core_test, timeout: 120)

# The window and its dialogs, against the same stand-in for Podman. Exits 77 without a display.
if get_option('app')
    ui_test = executable(
        'ui-test',
        'UiTest.vala',
        'FakeServer.vala',
        dependencies: app_dep,
        build_by_default: false
    )
    test('ui', ui_test, timeout: 300)
endif

# By hand, against the real Podman: live-bridge <container> <command>
executable('live-bridge', 'LiveBridge.vala', dependencies: core_dep)
