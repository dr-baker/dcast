import Foundation

/// Turns macOS Spotlight app-usage metadata into bounded `LauncherVisit` seeds.
enum SpotlightRankingSeed {
    struct AppUsage: Equatable, Sendable {
        let bundleID: String
        let useCount: Int
        let lastUsedAt: Date?
        let usedDates: [Date]
    }

    struct Outcome: Codable, Equatable, Sendable {
        let imported: Int
        let unchanged: Int

        var found: Int { imported + unchanged }

        var message: String {
            if imported > 0 {
                return String(localized: "Imported usage for \(imported) apps.")
            }
            if unchanged > 0 {
                return String(localized: "Launcher ranking already includes your Mac’s app usage.")
            }
            return String(localized: "No app usage data found in Spotlight.")
        }
    }

    /// Half a real launch per doubling keeps seeded history easy for live habits to overtake.
    static let seedWeight = LauncherRankingStore.visitWeight / 2
    /// Caps lifetime counts so roughly six launcher visits can overtake any Spotlight prior.
    static let maxSeedScore = LauncherRankingStore.visitWeight * 6

    private struct Aggregate {
        var useCount: Double = 0
        var lastUsedAt: Date?
        var usedDates: Set<Date> = []
    }

    static func visits(
        from records: [AppUsage], now: Date, excluding excludedBundleIDs: Set<String> = []
    ) -> [String: LauncherVisit] {
        var byBundle: [String: Aggregate] = [:]
        for record in records {
            guard !record.bundleID.isEmpty, !excludedBundleIDs.contains(record.bundleID) else {
                continue
            }
            var aggregate = byBundle[record.bundleID] ?? Aggregate()
            aggregate.useCount += Double(max(0, record.useCount))
            if let lastUsedAt = record.lastUsedAt, lastUsedAt <= now {
                aggregate.lastUsedAt = aggregate.lastUsedAt.map { max($0, lastUsedAt) } ?? lastUsedAt
            }
            for date in record.usedDates where date <= now {
                aggregate.usedDates.insert(date)
            }
            byBundle[record.bundleID] = aggregate
        }

        var seeded: [String: LauncherVisit] = [:]
        for (bundleID, aggregate) in byBundle {
            let latestUsedDate = aggregate.usedDates.max()
            let openedAt: Date? =
                switch (aggregate.lastUsedAt, latestUsedDate) {
                case (let last?, let listed?): max(last, listed)
                case (let last?, nil): last
                case (nil, let listed?): listed
                case (nil, nil): nil
                }
            guard let openedAt else { continue }
            let effectiveCount = max(aggregate.useCount, Double(aggregate.usedDates.count), 1)
            let baseScore = min(maxSeedScore, 1 + seedWeight * log2(1 + effectiveCount))
            let anchor = LauncherRankingStore.anchor(forScore: baseScore, at: openedAt)
            guard anchor > now else { continue }
            seeded[bundleID] = LauncherVisit(anchor: anchor, openedAt: openedAt, searchTerms: [])
        }
        return seeded
    }
}
