import Foundation
import Testing
@testable import LoopbackAPI

@Suite struct ValueTests {
    @Test(arguments: [
        ("2026-03-01T06:30:00Z", 0.0), ("2026-03-01T06:30:00.250000Z", 0.25), ("2026-03-01T07:30:00+01:00", 0.0),
        ("2026-03-01T06:30:00.5+00:00", 0.5),
    ])
    func readsTheServersTimes(text: String, fraction: Double) throws {
        let date = try #require(LoopbackJSON.date(from: text))
        #expect(abs(date.timeIntervalSince1970 - 1_772_346_600 - fraction) < 0.001)
    }

    @Test func aDayDependsOnWhereYouAre() {
        let moment = Date(timeIntervalSince1970: 1_772_323_200) // 1 March, midnight UTC
        #expect(CalendarDay(moment, in: .gmt).description == "2026-03-01")
        #expect(CalendarDay(moment, in: TimeZone(identifier: "America/New_York")!).description == "2026-02-28")
    }

    @Test func aDayWithoutAMidnightStillStarts() throws {
        // The clocks go forward at 00:00 in Cairo that day.
        let cairo = try #require(TimeZone(identifier: "Africa/Cairo"))
        let day = try #require(CalendarDay("2026-04-24"))
        #expect(CalendarDay(day.start(in: cairo), in: cairo) == day)
    }

    @Test(arguments: ["2026-3-1", "2026-13-01", "", "01-03-2026", "2026-03-01T00:00"])
    func otherTextIsNoDay(text: String) {
        #expect(CalendarDay(text) == nil)
    }

    @Test func comparesServerVersions() {
        #expect(ServerCompatibility(ServerVersion("0.1.54")) == .compatible)
        #expect(ServerCompatibility(ServerVersion("v0.1.99-beta")) == .compatible)
        #expect(ServerCompatibility(ServerVersion("0.1.9")) == .serverOutdated(ServerVersion(0, 1, 9)))
        #expect(ServerCompatibility(ServerVersion("0.2.0")) == .sdkOutdated(ServerVersion(0, 2, 0)))
        #expect(ServerCompatibility(ServerVersion("latest")) == .unknown)
    }

    @Test func readsAPairingLink() throws {
        let link = try #require(PairingLink("https://loopback.ardenlab.dev/connect/#server=https%3A%2F%2Fhost%3A8443%2F&user=sofia&code=a-b_c"))
        #expect(link.server.absoluteString == "https://host:8443")
        #expect(link.username == "sofia")
        #expect(link.code == "a-b_c")
    }

    @Test(arguments: [
        "https://evil.test/connect/#server=https%3A%2F%2Fhost&user=sofia&code=a",
        "http://loopback.ardenlab.dev/connect/#server=https%3A%2F%2Fhost&user=sofia&code=a",
        "https://loopback.ardenlab.dev/connect/#server=ftp%3A%2F%2Fhost&user=sofia&code=a",
        "https://loopback.ardenlab.dev/connect/#server=https%3A%2F%2Fhost&user=sofia",
        "https://loopback.ardenlab.dev/connect/?server=https%3A%2F%2Fhost&user=sofia&code=a",
    ])
    func otherLinksAreRefused(text: String) {
        #expect(PairingLink(text) == nil)
    }

    @Test func tidiesATypedAddress() throws {
        #expect(try ServerAddress.parse(" loopback.test/ ").absoluteString == "https://loopback.test")
        #expect(try ServerAddress.parse("http://10.0.0.2:8001").absoluteString == "http://10.0.0.2:8001")
        #expect(throws: LoopbackError.invalidAddress) { try ServerAddress.parse("https://me:pw@loopback.test") }
        #expect(throws: LoopbackError.invalidAddress) { try ServerAddress.parse("ftp://loopback.test") }
    }

    @Test func dropsSleepShorterThanASecond() {
        let start = Date(timeIntervalSince1970: 1000.2)
        #expect(SleepSample(start: start, end: start.addingTimeInterval(0.5), stage: .rem, source: "x") == nil)
        #expect(SleepSample(start: start, end: start.addingTimeInterval(1), stage: .rem, source: "x") != nil)
    }

    @Test func remembersStatePerAccount() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (one, two) = (UUID(), UUID())
        try StateFile<[Int]>(name: "x", account: one, directory: folder).save([1])
        #expect(StateFile<[Int]>(name: "x", account: one, directory: folder).load() == [1])
        #expect(StateFile<[Int]>(name: "x", account: two, directory: folder).load() == nil)
    }
}
