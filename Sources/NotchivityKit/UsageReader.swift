import Foundation

public struct UsageReader {
    private let localSources: [any UsageSource]
    /// Read on this Mac whichever quota source is selected, since the CLI proxy cannot serve it.
    private let antigravity: any UsageSource

    public init(
        localSources: [any UsageSource] = [UsageFetcher(), CodexUsageSource(), GrokUsageSource()],
        antigravity: any UsageSource = AntigravityUsageSource()
    ) {
        self.localSources = localSources
        self.antigravity = antigravity
    }

    public func fetch(previous: [AccountUsage], config: Config = .load()) async -> [AccountUsage] {
        async let antigravityReadings = antigravity.fetch(previous: previous)
        return await quotaSourceReadings(previous: previous, config: config) + antigravityReadings
    }

    private func quotaSourceReadings(previous: [AccountUsage], config: Config) async -> [AccountUsage] {
        if config.usesCLIProxy {
            return await CLIProxyUsageSource(baseURL: config.cliProxyURL ?? "").fetch(previous: previous)
        }
        return await withTaskGroup(of: (Int, [AccountUsage]).self) { group in
            for (index, source) in localSources.enumerated() {
                group.addTask { (index, await source.fetch(previous: previous)) }
            }
            var ordered = Array(repeating: [AccountUsage](), count: localSources.count)
            for await (index, readings) in group { ordered[index] = readings }
            return ordered.flatMap { $0 }
        }
    }
}
