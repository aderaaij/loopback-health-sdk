# Contributing

Issues and pull requests are welcome. One change per pull request, with tests for the logic that needs no phone.

```bash
swift test                                    # everything that needs no iPhone

xcodebuild test -scheme LoopbackHealthSDK-Package \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

The tests against a server use the admin's account to make an athlete and write data for them, so use a server you can throw away:

```bash
LOOPBACK_TEST_SERVER=http://127.0.0.1:8001 \
LOOPBACK_TEST_ADMIN=admin LOOPBACK_TEST_PASSWORD=… \
swift test --filter ServerContractTests
```

The example's project is made by [XcodeGen](https://github.com/yonaskolb/XcodeGen). After changing `Example/project.yml`: `xcodegen generate --spec Example/project.yml`.

Say in the pull request what you tried and where (simulator, phone, watch), and what you didn't. Use made-up values everywhere: no real health data, account, token or server address.
