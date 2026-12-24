import Foundation
import Testing

@testable import NotchivityKit

private let payload = Data(
    #"""
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-30T23:20:13Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.5,"reset_time":"2026-12-24T04:20:13Z"}]},
      {"name":"Claude and GPT models","buckets":[
        {"id":"3p-weekly","window":"weekly"},
        {"id":"3p-5h","window":"5h","remaining_fraction":1}]}]}}}
    """#.utf8)

@Suite struct AntigravityUsageTests {
    @Test func eachModelGroupReadsItsOwnWindows() throws {
        let readings = try AntigravityUsageSource.readings(from: payload)
        #expect(readings.map(\.label) == ["Antigravity Gemini", "Antigravity Claude and GPT"])
        #expect(readings[0].sessionPct == 50)
        #expect(readings[0].weeklyPct == 25)
        #expect(readings[0].sessionResetsAt == UsageParsing.epochSeconds("2026-12-24T04:20:13Z"))
        #expect(readings[1].sessionPct == 0)
        #expect(readings[1].weeklyPct == nil)
        #expect(readings.allSatisfy { $0.failure == nil })
    }

    @Test func notInstalledShowsNothingAndSignedOutOffersTheCLI() async {
        #expect(await AntigravityUsageSource(run: { nil }).fetch(previous: []).isEmpty)
        let signedOut = AntigravityUsageSource(run: {
            throw ShellError(description: "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.")
        })
        let readings = await signedOut.fetch(previous: [])
        #expect(readings.map(\.failure) == [.other("not signed in")])
        #expect(readings.first?.fix == .runInTerminal("agy"))
        let checks = await SetupDoctor().antigravityChecks(usage: readings)
        #expect(checks.first?.unreadLocalTool == "agy")
        #expect(checks.first?.blocking == false)
    }

    @Test func aFailedReadKeepsTheLastValues() async throws {
        let previous = try AntigravityUsageSource.readings(from: payload)
        let readings = await AntigravityUsageSource(run: { Data("{}".utf8) }).fetch(previous: previous)
        #expect(readings.map(\.sessionPct) == [50, 0])
        #expect(readings.allSatisfy { $0.failure == .unreadable })
    }

    @Test func antigravityIsReadBesideTheCLIProxy() async {
        var config = Config()
        config.cliProxyURL = "not-a-url"
        let readings = await UsageReader(localSources: [], antigravity: AntigravityUsageSource(run: { payload }))
            .fetch(previous: [], config: config)
        #expect(readings.map(\.provider) == [.claude, .antigravity, .antigravity])
        let checks = await SetupDoctor().quotaChecks(usage: readings, config: config)
        #expect(checks.map(\.title) == ["CLI proxy: CLI proxy", "usage for Antigravity Gemini", "usage for Antigravity Claude and GPT"])
    }
}
