import CoreServices
import Foundation

/// Reads Spotlight usage metadata for installed apps across the configured search scopes.
enum SpotlightRankingScanner {
    private static let useCountKey = "kMDItemUseCount"
    private static let usedDatesKey = "kMDItemUsedDates"
    private static let lastUsedDateKey = kMDItemLastUsedDate as String

    nonisolated static func scan(
        scopes: [String], excluding excludedBundleIDs: Set<String> = []
    ) -> [SpotlightRankingSeed.AppUsage] {
        Signposts.interval("SpotlightRankingScanner.scan") {
            var seenPaths = Set<String>()
            var candidates: [(bundleID: String, item: MDItem)] = []
            for url in SearchScopes.appBundles(in: scopes) {
                let realPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard seenPaths.insert(realPath).inserted else { continue }
                guard let bundleID = Bundle(url: url)?.bundleIdentifier,
                    !bundleID.isEmpty, !excludedBundleIDs.contains(bundleID),
                    let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL)
                else { continue }
                candidates.append((bundleID, item))
            }
            guard !candidates.isEmpty else { return [] }

            let attributes = readAttributes(for: candidates.map(\.item))
            var usage: [SpotlightRankingSeed.AppUsage] = []
            usage.reserveCapacity(candidates.count)
            for (candidate, values) in zip(candidates, attributes) {
                let useCount = (values[useCountKey] as? NSNumber)?.intValue ?? 0
                let lastUsedAt = values[lastUsedDateKey] as? Date
                let usedDates = values[usedDatesKey] as? [Date] ?? []
                guard useCount > 0 || lastUsedAt != nil || !usedDates.isEmpty else { continue }
                usage.append(
                    SpotlightRankingSeed.AppUsage(
                        bundleID: candidate.bundleID, useCount: useCount,
                        lastUsedAt: lastUsedAt, usedDates: usedDates))
            }
            return usage
        }
    }

    /// One IPC round-trip to Spotlight for all bundles, falling back per item if batching declines.
    nonisolated private static func readAttributes(for items: [MDItem]) -> [[String: Any]] {
        let keyNames = [lastUsedDateKey, useCountKey, usedDatesKey]
        let keys = [kMDItemLastUsedDate, useCountKey as CFString, usedDatesKey as CFString] as CFArray
        if let batched = MDItemsCopyAttributes(items as CFArray, keys) as? [Any],
            batched.count == items.count
        {
            return batched.map { decodeBatchRow($0, keyNames: keyNames) }
        }
        return items.map { item in
            (MDItemCopyAttributes(item, keys) as? [String: Any]) ?? [:]
        }
    }

    /// Accepts both dictionary rows and the SDK-documented positional array / `kCFNull` rows.
    nonisolated private static func decodeBatchRow(_ row: Any, keyNames: [String]) -> [String: Any] {
        if row is NSNull { return [:] }
        if let dict = row as? [String: Any] { return dict }
        guard let values = row as? [Any], values.count == keyNames.count else { return [:] }
        var dict: [String: Any] = [:]
        for (key, value) in zip(keyNames, values) where !(value is NSNull) {
            dict[key] = value
        }
        return dict
    }
}
