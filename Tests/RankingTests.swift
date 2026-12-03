import Foundation

@main
struct RankingTests {
    @MainActor
    static func main() async {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinycast-ranking-\(UUID().uuidString).json")

        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let store = LauncherRankingStore(fileURL: fileURL) { clock }
        var failures = 0

        func check(_ description: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                print("PASS  \(description)")
            } else {
                print("FAIL  \(description)")
                failures += 1
            }
        }

        func usage(_ key: String) -> LauncherUsage { store.snapshot().usage(for: key) }
        func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 0.001 }
        let day: TimeInterval = 86_400

        // MARK: - The query fold

        check("a term trims surrounding whitespace", LauncherRankingStore.normalize(" wha \n") == "wha")
        check("a term folds case", LauncherRankingStore.normalize("WhA") == "wha")
        check("a term folds diacritics", LauncherRankingStore.normalize("Café") == "cafe")
        // Matching folds width, so learning must too, or an IME's picks land in an unread bucket.
        check("a term folds full-width input", LauncherRankingStore.normalize("ｃａｆｅ") == "cafe")
        check("a term is stored as the ranking reads it", LauncherRankingStore.normalize("微信") == "wei xin")
        check(
            "a term folds without a locale",
            LauncherRankingStore.normalize("I") == "i"
                && LauncherRankingStore.normalize("I")
                    != "I".folding(options: [.caseInsensitive], locale: Locale(identifier: "tr_TR"))
        )

        // MARK: - Frecency

        let safari = "com.apple.Safari"
        check("an unvisited entry reads as never used", usage(safari) == .unused)
        check("an empty store says so", store.isEmpty)
        store.visit(itemKey: safari, query: "saf")
        check("one visit scores 101", near(usage(safari).frecency, 101))
        check("…and is remembered", store.hasRanking(for: safari) && !store.isEmpty)
        clock += 10 * day
        check("ten days halve it", near(usage(safari).frecency, 50.5))
        store.visit(itemKey: safari, query: nil)
        check("a visit adds 100 to what is left", near(usage(safari).frecency, 150.5))
        clock += 200 * day
        check("a long silence floors it at 1", usage(safari).frecency == 1)

        let order = [0.0, 3, 30].map { offset -> Bool in
            let early = LauncherVisit(anchor: clock + 5 * day, openedAt: clock, searchTerms: [])
            let late = LauncherVisit(anchor: clock + 6 * day, openedAt: clock, searchTerms: [])
            let at = clock + offset * day
            let a = LauncherRankingStore.usage(of: early, at: at).frecency
            let b = LauncherRankingStore.usage(of: late, at: at).frecency
            return offset < 5 ? b > a : a == b
        }
        check("a later anchor stays ahead until both floor", order.allSatisfy { $0 })

        // MARK: - Search terms

        let slack = "com.tinyspeck.slackmacgap"
        store.visit(itemKey: slack, query: " Sa ")
        check("a visit keeps its folded term", usage(slack).searchTerms == ["sa"])
        for term in ["sl", "slack", "sa", "s"] { store.visit(itemKey: slack, query: term) }
        check("only the newest three distinct terms stay", usage(slack).searchTerms == ["slack", "sa", "s"])
        store.visit(itemKey: slack, query: "")
        store.visit(itemKey: slack, query: String(repeating: "x", count: 65))
        check(
            "an empty or pasted query leaves the terms alone",
            usage(slack).searchTerms == ["slack", "sa", "s"])
        clock += 18 * day
        check("terms stop counting after seventeen days", usage(slack).searchTerms.isEmpty)
        check("…while the score still does", usage(slack).frecency > 1)
        store.visit(itemKey: slack, query: "sl")
        check("a fresh open brings the terms back", usage(slack).searchTerms == ["sa", "s", "sl"])

        // MARK: - Persistence

        await store.flush()
        let reloaded = LauncherRankingStore(fileURL: fileURL) { clock }
        check("a visit survives a relaunch", reloaded.visits[slack] == store.visits[slack])
        check("an entry whose score has floored is pruned on load", !reloaded.hasRanking(for: safari))
        check("…the live one stays", reloaded.hasRanking(for: slack))

        let revision = store.revision
        store.reset(itemKey: slack)
        check("a reset forgets one entry", !store.hasRanking(for: slack))
        check("…and moves the revision", store.revision != revision)
        let unchanged = store.revision
        store.reset(itemKey: "missing")
        check("resetting nothing leaves the revision", store.revision == unchanged)
        store.visit(itemKey: "a", query: nil)
        store.visit(itemKey: "b", query: nil)
        store.resetAll()
        check("reset all empties the table", store.isEmpty)

        store.replace([
            "kept": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: ["k"]),
            "stale": LauncherVisit(anchor: clock - day, openedAt: clock - 90 * day, searchTerms: []),
            "": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: [])
        ])
        check("an import keeps only live, keyed entries", Array(store.visits.keys) == ["kept"])

        // MARK: - Spotlight ranking seed

        let mail = "com.apple.mail"
        let terminal = "com.apple.Terminal"
        let selfApp = "com.abueammar.tinycast"
        let rawRecords: [SpotlightRankingSeed.AppUsage] = [
            .init(bundleID: safari, useCount: 120, lastUsedAt: clock - day, usedDates: []),
            .init(bundleID: terminal, useCount: 12, lastUsedAt: clock, usedDates: []),
            .init(bundleID: mail, useCount: 4, lastUsedAt: clock - 120 * day, usedDates: []),
            .init(bundleID: selfApp, useCount: 500, lastUsedAt: clock, usedDates: []),
            .init(bundleID: "", useCount: 50, lastUsedAt: clock, usedDates: []),
            .init(bundleID: "com.example.nodate", useCount: 10, lastUsedAt: nil, usedDates: []),
            .init(
                bundleID: "com.example.datesonly", useCount: 0, lastUsedAt: nil,
                usedDates: [clock - 2 * day, clock - day]),
            .init(
                bundleID: "com.example.future", useCount: 3, lastUsedAt: clock + 5 * day,
                usedDates: []),
            .init(
                bundleID: "com.example.futurefallback", useCount: 4, lastUsedAt: clock + 5 * day,
                usedDates: [clock - day]),
            .init(
                bundleID: "com.example.split", useCount: 5, lastUsedAt: clock - 3 * day,
                usedDates: []),
            .init(
                bundleID: "com.example.split", useCount: 20, lastUsedAt: clock - day,
                usedDates: []),
            .init(
                bundleID: "com.example.huge", useCount: Int.max, lastUsedAt: clock,
                usedDates: []),
            .init(
                bundleID: "com.example.huge", useCount: Int.max, lastUsedAt: clock,
                usedDates: [])
        ]
        let seeded = SpotlightRankingSeed.visits(from: rawRecords, now: clock, excluding: [selfApp])
        let combinedReference = SpotlightRankingSeed.visits(
            from: [.init(bundleID: "com.example.split", useCount: 25, lastUsedAt: clock - day, usedDates: [])],
            now: clock)

        check("Spotlight seed skips self, empty, dateless, future-only and stale apps",
            seeded[selfApp] == nil && seeded[""] == nil && seeded["com.example.nodate"] == nil
                && seeded["com.example.future"] == nil && seeded[mail] == nil)
        check("Spotlight seed ranks higher usage above lower recent usage",
            (seeded[safari]?.anchor ?? .distantPast) > (seeded[terminal]?.anchor ?? .distantFuture))
        check("Spotlight seed accepts usedDates when lastUsedAt is nil",
            seeded["com.example.datesonly"]?.openedAt == clock - day)
        check("Spotlight seed ignores future lastUsedAt and falls back to valid past usedDates",
            seeded["com.example.futurefallback"]?.openedAt == clock - day)
        check("Spotlight seed sums duplicate bundle copies exactly",
            seeded["com.example.split"] == combinedReference["com.example.split"])
        check("Spotlight seed handles Int.max duplicate counts without overflow and caps at maxSeedScore",
            near(
                LauncherRankingStore.usage(of: seeded["com.example.huge"], at: clock).frecency,
                SpotlightRankingSeed.maxSeedScore))
        check("Spotlight seed writes no search terms", seeded.values.allSatisfy(\.searchTerms.isEmpty))

        // MARK: - Merge

        store.resetAll()
        store.visit(itemKey: terminal, query: "trm")
        store.visit(itemKey: "com.example.strong", query: "str")
        for _ in 0..<8 { store.visit(itemKey: "com.example.strong", query: nil) }
        let strongBefore = store.visits["com.example.strong"]
        let beforeMergeRev = store.revision
        let firstMerge = store.merge([
            safari: seeded[safari]!,
            terminal: seeded[terminal]!,
            "com.example.strong": seeded["com.example.huge"]!,
            "stale": LauncherVisit(anchor: clock - day, openedAt: clock - 90 * day, searchTerms: [])
        ])
        check("merge inserts new apps and boosts weaker ones without downgrading stronger",
            firstMerge.applied == 2 && firstMerge.unchanged == 1 && store.visits["stale"] == nil)
        check("merge keeps live search terms on boosted entries",
            store.visits[terminal]?.searchTerms == ["trm"])
        check("merge leaves stronger existing entries untouched",
            store.visits["com.example.strong"] == strongBefore)
        check("merge bumps revision when entries change", store.revision != beforeMergeRev)

        // Recomputing from unchanged raw metadata at a later clock time must remain a no-op.
        clock += 60
        let revAfterFirst = store.revision
        let recomputed = SpotlightRankingSeed.visits(from: rawRecords, now: clock, excluding: [selfApp])
        let secondMerge = store.merge([
            safari: recomputed[safari]!,
            terminal: recomputed[terminal]!
        ])
        check("repeating the same import at a later time is a no-op",
            secondMerge.applied == 0 && secondMerge.unchanged == 2 && store.revision == revAfterFirst)

        // Advancing openedAt on an entry whose terms already expired must not resurrect them.
        let expiredKey = "com.example.expired-terms"
        store.replace([
            expiredKey: LauncherVisit(
                anchor: clock + 2 * day, openedAt: clock - 20 * day, searchTerms: ["old"])
        ])
        let expiredMerge = store.merge([
            expiredKey: LauncherVisit(anchor: clock + 5 * day, openedAt: clock, searchTerms: [])
        ])
        check("merge drops 20-day-old search terms when advancing openedAt",
            expiredMerge.applied == 1 && store.visits[expiredKey]?.searchTerms == [])

        // A recently opened entry whose anchor already floored in memory must also drop stale terms.
        let flooredKey = "com.example.floored-terms"
        store.replace([
            flooredKey: LauncherVisit(
                anchor: clock + 1, openedAt: clock, searchTerms: ["stale"])
        ])
        clock += 5
        let flooredMerge = store.merge([
            flooredKey: LauncherVisit(anchor: clock + 5 * day, openedAt: clock, searchTerms: [])
        ])
        check("merge drops search terms whose anchor already floored",
            flooredMerge.applied == 1 && store.visits[flooredKey]?.searchTerms == [])

        // A wholesale reset during an async scan invalidates its merge; a live visit does not.
        store.resetAll()
        let genOnEmpty = store.resetGeneration
        store.resetAll()
        check("resetAll bumps resetGeneration even on an empty store",
            store.resetGeneration != genOnEmpty)

        store.visit(itemKey: safari, query: "saf")
        let scanGeneration = store.resetGeneration
        let scanTask = Task { @MainActor () -> Bool in
            await Task.yield()
            guard store.resetGeneration == scanGeneration else { return false }
            store.merge([terminal: seeded[terminal]!])
            return true
        }
        store.resetAll()
        let mergedAfterReset = await scanTask.value
        check("a reset during a pending scan prevents stale results from merging",
            !mergedAfterReset && store.isEmpty)

        let liveGeneration = store.resetGeneration
        let liveScanTask = Task { @MainActor () -> Bool in
            await Task.yield()
            guard store.resetGeneration == liveGeneration else { return false }
            store.merge([terminal: seeded[terminal]!])
            return true
        }
        store.visit(itemKey: safari, query: "saf")
        let mergedAfterVisit = await liveScanTask.value
        check("an ordinary visit during a scan survives alongside the merged results",
            mergedAfterVisit && store.visits[safari]?.searchTerms == ["saf"]
                && store.visits[terminal] != nil)

        await store.flush()
        try? FileManager.default.removeItem(at: fileURL)

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
