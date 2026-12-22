# Loopback Health SDK

A Swift package for apps that work with a [Loopback Server](https://github.com/aderaaij/loopback-training-server). The server owns the API: read its routes and its `CLAUDE.md` before changing what is sent or expected. `README.md` is for people who use the package, `CONTRIBUTING.md` has the commands.

## Layout

- `Sources/LoopbackAPI`: every request, sign-in, and the wire types. Builds without Health, also on Linux, where CI runs it against a real server.
- `Sources/LoopbackHealth`: `HealthReader` reads, `HealthSync` decides what goes when. Arithmetic is in `WorkoutMath` and decisions are in `SyncState`, both free of HealthKit so that `swift test` covers them.
- `Sources/LoopbackWorkouts`: `SessionBuilder` (session to WorkoutKit), `WatchSchedule` (what is on the watch), `SessionPlacement` (what fits).

## Rules

- **An upload without `planWorkoutId` undoes the workout's link to its session.** That is why `HealthSync` reads the server's workouts before its first upload and sends the known link along with each resend.
- **Days are sent whole.** The server replaces a day's figure with what it gets, so a window opens on local midnight. Fields left out stay as they were.
- **A locked phone is not "no data".** `HealthReader` lets that error through; taking it for empty would store a run without its heart rate. Only "no data" and "not asked" count as empty.
- **Every Health type that is read is listed in `DataDomain.healthTypes`**, in the domain it belongs to. While a domain is off, none of it is asked for, read or sent.
- **The token goes to no other host.** The transport follows no redirects; `LoopbackClient` allows one from http to https on the same host.
- **Never schedule past `maxAllowedScheduledWorkoutCount`**: WorkoutKit then drops nearly the whole schedule.
- `WorkoutScheduler` compares the exact date components when removing, so `WatchSchedule` remembers what it scheduled with.
- A change that needs a newer server raises `ServerCompatibility.requiredVersion` and the version in the README.
- Public API gets a doc comment that says what the caller has to know. No dependencies.
- Made-up data only: no real health data, account, token or server address, in code, tests, commits or pull requests.
- Say what was tried and where. A simulator proves nothing about background delivery or the watch; the README's "What has been tested" is kept true.
