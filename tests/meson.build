core_test = executable('core-test', 'CoreTest.vala', dependencies: core_dep)
test('core', core_test, timeout: 120)

# By hand, against the real Podman: live-bridge <container> <command>
executable('live-bridge', 'LiveBridge.vala', dependencies: core_dep)
