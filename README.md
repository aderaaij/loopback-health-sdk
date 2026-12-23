# Loopback Health SDK

A Swift package for building your own iPhone app on top of a [Loopback Server](https://github.com/aderaaij/loopback-training-server), the self-hosted server that keeps an athlete's training and lets an AI assistant coach from it. It does what the [Loopback app](https://github.com/aderaaij/loopback-training-app) does under its screens: sign in, send Apple Health data, read the plan, and put sessions on an Apple Watch. The screens are yours.

> **Version 0.1.** The API can still change between minor versions. What has and hasn't been tried on a real phone is under [What has been tested](#what-has-been-tested).

| Module | What it does | Platforms |
| --- | --- | --- |
| `LoopbackAPI` | Sign-in, workouts, health data, plans, sessions. No Health needed. | iOS 18, macOS 15, watchOS 11 |
| `LoopbackHealth` | Reads Apple Health and keeps the server up to date, in the background too | iOS 18 |
| `LoopbackWorkouts` | Puts planned sessions in the Workout app on Apple Watch | iOS 18 |

There are no other dependencies. The SDK talks to the athlete's own server and to nothing else.

## Install

In Xcode: **File → Add Package Dependencies**, with this repository's address. Or in a `Package.swift`:

```swift
.package(url: "https://github.com/aderaaij/loopback-health-sdk", .upToNextMinor(from: "0.1.0"))
```

The server has to be version 0.1.54 or newer, of the 0.1 line. `session.compatibility` tells you when it isn't.

## Sign in

```swift
import LoopbackAPI

let session = LoopbackSession(store: KeychainCredentialStore())

try await session.signIn(server: "loopback.example.com", username: name, password: password)

if let client = session.client {
    let plans = try await client.plans(status: "active")
    let agenda = try await client.calendar()
    let runs = try await client.workouts(activityType: "running", limit: 20)
}
```

`LoopbackSession` is observable, so a SwiftUI view can switch on `session.state`. It stays signed in between launches, and turns `.expired` when the server no longer accepts the token.

The dashboard's QR code works too: scan it **inside your app** and hand the text to `PairingLink`, then `session.signIn(with: link)`. The iPhone's own camera opens the Loopback app for such a code, not yours.

## Send Apple Health data

```swift
import LoopbackHealth

let sync = HealthSync(client: client, account: account.id)

try await sync.setSharing([.training, .recovery])   // what the athlete chose
try await sync.requestAuthorization()               // iOS asks for exactly that
await sync.start()                                  // syncs now, and listens
```

Your app needs:

- the **HealthKit** capability, with **Background Delivery** on;
- `NSHealthShareUsageDescription` in its Info.plist. App Store Connect has also asked for `NSHealthUpdateUsageDescription`, even of an app that only reads.

Then:

- **Make `HealthSync` and call `start()` each time the app launches**, in the app's initializer and not in a view. iOS launches the app in the background for new data, and no view appears then. On iOS 27 the athlete also has to leave Background App Refresh on for it.
- **Signing out**: `await sync.stop()`, then `await session.signOut()`.
- `sync.reports()` gives a `SyncReport` for each round, with what failed and why.

What is read and sent, per domain:

| Domain | Data |
| --- | --- |
| `.training` | Workouts of every kind, with route, splits, heart rate, power, running form, effort and recovery after the run. Always on. |
| `.recovery` | Sleep, resting heart rate, HRV, breathing, blood oxygen, wrist temperature |
| `.body` | Weight, body composition, VO₂ max |
| `.activity` | Steps and energy per day, and cadence in a run |
| `.nutrition` | Food and drink per day |

A domain that is off is not asked for, not read and not sent. The choice is also kept on the server, where it decides what the coach sees.

To read Health without sending anything, use `HealthReader`.

## Put sessions on the watch

```swift
import LoopbackWorkouts

let watch = WatchSchedule(client: client, account: account.id)
if await watch.requestAuthorization() {
    try await watch.sync()   // when the app opens
}

// Finished runs then find their session by themselves:
let sync = HealthSync(client: client, account: account.id, matcher: watch.matcher)
```

## Good to know

- **One app per account does the syncing.** The server keeps one choice of what is shared and hands each planned session out once, so two apps on one account (yours and Loopback's) get in each other's way. Use a second account on the server while you build.
- **Moving over from the Loopback app is safe.** The SDK first looks up which workouts the server has, and leaves those and their links to the plan as they are.
- **A token gives access to the whole account**, not to a part of it. Keep it in the Keychain, where `KeychainCredentialStore` puts it.
- **Plain `http` addresses** need an App Transport Security exception in your app. `NSAllowsLocalNetworking` covers a server on the home network.
- **Health never says that reading was refused.** It looks the same as having no data, so don't tell the athlete either one as a fact.
- **A workout deleted in Health stays on the server.** Use `client.deleteWorkout(id:)`.
- **Not covered yet**: shoes, fuelling, setbacks, and the reasons for a skipped session. `client.value(_:_:)` and `client.send(_:_:)` reach any endpoint; your server lists them at `/docs`.
- **Your app needs its own name and icon.** Loopback's are not part of the license.

## Example app

`Example/LoopbackExample.xcodeproj` is a small SwiftUI app with all three modules. In the simulator it can fill Health with made-up data. For a server to try it on, the server's README has a [disposable demo stack](https://github.com/aderaaij/loopback-training-server).

## What has been tested

- The unit tests, on macOS and in the iOS 27 simulator.
- The requests, against a Loopback Server 0.1.54 (`Tests/ServerContractTests`).
- The example app in the iOS 27 simulator, with made-up Health data: signing in, sharing, sending a run, days, nights and meals, and starting over on an account that already had the run.
- The example app on a real iPhone with real Health data: signing in and syncing.

Not yet: delivery in the background, and scheduling on an Apple Watch, which the simulator refuses.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). MIT licensed.
