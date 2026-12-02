import Foundation

enum SnippetKeywordListenerStatus: Equatable, Sendable {
    case off
    case needsAccessibility
    case active
}

struct SnippetKeywordLifecyclePolicy: Sendable {
    enum TapState: Equatable, Sendable {
        case absent
        case disabled
        case active
    }

    enum TapAction: Equatable, Sendable {
        case none
        case install
        case reenable
        case tearDown
    }

    struct Decision: Equatable, Sendable {
        let status: SnippetKeywordListenerStatus
        let tapAction: TapAction
    }

    static func decide(
        isRequested: Bool,
        isSessionActive: Bool,
        hasAccessibility: Bool,
        tapState: TapState
    ) -> Decision {
        guard isRequested else {
            return Decision(
                status: .off,
                tapAction: tapState == .absent ? .none : .tearDown)
        }
        guard isSessionActive, hasAccessibility else {
            return Decision(
                status: .needsAccessibility,
                tapAction: tapState == .absent ? .none : .tearDown)
        }

        switch tapState {
        case .absent:
            return Decision(status: .needsAccessibility, tapAction: .install)
        case .disabled:
            return Decision(status: .needsAccessibility, tapAction: .reenable)
        case .active:
            return Decision(status: .active, tapAction: .none)
        }
    }
}

enum SnippetExpansionMode: String, CaseIterable, Identifiable, Sendable {
    case immediately
    case afterDelimiterKeeping
    case afterDelimiterDiscarding

    var id: Self { self }

    var title: String {
        switch self {
        case .immediately: String(localized: "Immediately")
        case .afterDelimiterKeeping: String(localized: "After delimiter, keep it")
        case .afterDelimiterDiscarding: String(localized: "After delimiter, discard it")
        }
    }
}

struct SnippetKeywordPolicy: Sendable {
    enum LeadingBoundary: Equatable, Sendable {
        case unrestricted, observed, unverified
    }

    struct Keyword: Equatable, Sendable {
        let snippetID: StoredSnippet.ID
        let value: String

        init(snippetID: StoredSnippet.ID, value: String) {
            self.snippetID = snippetID
            self.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Match: Equatable, Sendable {
        let snippetID: StoredSnippet.ID
        let keyword: String
        let delimiter: String
        let keepsDelimiter: Bool
        let leadingBoundary: LeadingBoundary

        var typedSuffix: String { keyword + delimiter }
        var keptDelimiter: String { keepsDelimiter ? delimiter : "" }
    }

    struct Options: Equatable, Sendable {
        var mode: SnippetExpansionMode = .immediately
        var expandsWithinWords = false
        var overridesSystemReplacements = false

        var allowsEmbeddedKeywords: Bool { mode == .immediately && expandsWithinWords }
        var defersToSystemReplacements: Bool { mode != .immediately || !overridesSystemReplacements }
    }

    enum Input: Equatable, Sendable {
        case text(String)
        case deleteBackward
        case reset
        case ignored
    }

    static let timeout: TimeInterval = 15
    static let maximumBufferLength = 256

    static func firstKeywordConflict(
        for keyword: Keyword,
        in records: [StoredSnippet]
    ) -> StoredSnippet? {
        guard !keyword.value.isEmpty, keyword.value.count <= maximumBufferLength else { return nil }
        return records.filter { record in
            record.id != keyword.snippetID && record.snippet.isEnabled
                && record.snippet.keyword.map {
                    Keyword(snippetID: record.id, value: $0).value == keyword.value
                } == true
        }.min { $0.id < $1.id }
    }

    private(set) var keywords: [Keyword] = []
    private(set) var buffer = ""
    private(set) var options: Options
    private var lastInputAt: Date?

    init(keywords: [Keyword] = [], options: Options = .init()) {
        self.options = options
        update(keywords)
    }

    mutating func configure(_ options: Options) {
        guard self.options != options else { return }
        self.options = options
        reset()
    }

    mutating func update(_ keywords: [Keyword]) {
        self.keywords =
            keywords
            .filter { !$0.value.isEmpty && $0.value.count <= Self.maximumBufferLength }
            .sorted {
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                return $0.snippetID < $1.snippetID
            }
        reset()
    }

    mutating func process(_ input: Input, at now: Date) -> Match? {
        if case .ignored = input { return nil }
        if let lastInputAt, now.timeIntervalSince(lastInputAt) > Self.timeout {
            reset()
        }

        let text: String
        switch input {
        case .ignored:
            return nil
        case .reset:
            reset()
            return nil
        case .deleteBackward:
            lastInputAt = now
            if !buffer.isEmpty { buffer.removeLast() }
            return nil
        case .text(let inserted):
            lastInputAt = now
            text = inserted
            buffer.append(inserted)
        }
        defer {
            // A full-length keyword still needs room for its leading boundary and a delimiter.
            let limit = Self.maximumBufferLength + 1
            if buffer.count > limit { buffer.removeFirst(buffer.count - limit) }
        }

        var candidate = buffer[...]
        var delimiter = ""
        if options.mode != .immediately {
            guard let last = text.last, Self.isDelimiter(last) else { return nil }
            candidate = candidate.dropLast()
            delimiter = String(last)
        }

        guard let keyword = keywords.first(where: {
            guard candidate.hasSuffix($0.value) else { return false }
            guard !options.allowsEmbeddedKeywords,
                let preceding = candidate.dropLast($0.value.count).last
            else { return true }
            return Self.isDelimiter(preceding)
        }) else {
            return nil
        }
        let leadingBoundary: LeadingBoundary =
            if options.allowsEmbeddedKeywords {
                .unrestricted
            } else if candidate.count > keyword.value.count {
                .observed
            } else {
                .unverified
            }
        reset()
        return Match(
            snippetID: keyword.snippetID,
            keyword: keyword.value,
            delimiter: delimiter,
            keepsDelimiter: options.mode == .afterDelimiterKeeping,
            leadingBoundary: leadingBoundary)
    }

    static func isDelimiter(_ character: Character) -> Bool {
        character.isWhitespace
            || (character.isPunctuation && character != "-" && character != "_")
            || character.isSymbol
    }

    mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        lastInputAt = nil
    }

    static func classifyInput(
        text: String?,
        isSynthetic: Bool,
        secureEventInputEnabled: Bool,
        isFlagsChanged: Bool,
        isKeyDown: Bool,
        hasCommandOrControl: Bool,
        isResetKey: Bool,
        isDeleteBackward: Bool
    ) -> Input {
        if isSynthetic { return .ignored }
        if secureEventInputEnabled || hasCommandOrControl || isResetKey { return .reset }
        if isFlagsChanged { return .ignored }
        guard isKeyDown else { return .ignored }
        if isDeleteBackward { return .deleteBackward }
        guard let text else { return .reset }
        return .text(text)
    }
}
