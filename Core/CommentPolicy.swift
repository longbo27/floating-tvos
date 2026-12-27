import Foundation

struct CommentPolicy: Codable, Equatable, Sendable {
    private struct DisplayPreset {
        let opacity, size, speed, density: Int
        static let projection = DisplayPreset(opacity: 100, size: 42, speed: 75, density: 12)
        static let standard = DisplayPreset(opacity: 85, size: 36, speed: 100, density: 24)
    }

    var enabled = true
    var scrolling = true
    var top = true
    var bottom = true
    var reversed = true
    var colored = true
    var special = false
    var collapse = true
    var protectSubtitles = true
    var avoidFaces = false
    // Missing in older saves. Their original colors and custom settings remain intact.
    var projector: Bool? = true
    var bold = true
    var outline = true
    var level = 0
    var opacity = DisplayPreset.projection.opacity
    var area = 50
    var size = DisplayPreset.projection.size
    var speed = DisplayPreset.projection.speed
    var density = DisplayPreset.projection.density
    var keywords: [String] = []
    var expressions: [String] = []
    var senders: Set<String> = []

    var projectorEnabled: Bool { projector == true }

    var hasDisplayAdjustments: Bool {
        let preset = projectorEnabled ? DisplayPreset.projection : .standard
        return opacity != preset.opacity || size != preset.size || speed != preset.speed ||
            density != preset.density || area != 50 || !bold || !outline
    }

    mutating func applyDisplayPreset(projector: Bool) {
        self.projector = projector
        let preset = projector ? DisplayPreset.projection : .standard
        opacity = preset.opacity
        size = preset.size
        speed = preset.speed
        density = preset.density
        area = 50
        bold = true
        outline = true
    }

    func filtered(_ items: [Danmaku]) -> [Danmaku] {
        guard enabled else { return [] }
        let patterns = expressions.compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
        var previous = [String: Double]()
        var output = [Danmaku]()
        output.reserveCapacity(min(items.count, 1024))
        for (index, original) in items.enumerated() {
            if index.isMultiple(of: 64), Task.isCancelled { return [] }
            guard level == 0 || original.weight > level,
                  colored || original.color == 0xFFFFFF,
                  !senders.contains(original.sender),
                  let item = prepared(original) else { continue }
            let text = item.text
            if keywords.contains(where: { text.localizedCaseInsensitiveContains($0) }) { continue }
            if patterns.contains(where: { Self.matches($0, text) }) { continue }
            if collapse {
                let key = text.lowercased().filter { !$0.isWhitespace }
                if let time = previous[key], item.time - time < 8 { continue }
                previous[key] = item.time
            }
            output.append(item)
        }
        return output
    }

    // A regex is a local preference. Give ICU a cancellation point for costly matches.
    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(2))
        var found = false
        regex.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..., in: text)) {
            result, _, stop in
            if result != nil { found = true }
            if found || Task.isCancelled || ContinuousClock.now > deadline { stop.pointee = true }
        }
        return found
    }

    private func prepared(_ item: Danmaku) -> Danmaku? {
        switch item.mode {
        case 1...3: return scrolling ? item : nil
        case 4: return bottom ? item : nil
        case 5: return top ? item : nil
        case 6: return reversed ? item : nil
        case 7 where special:
            // Only show the plain caption from an advanced message. Never run scripts.
            guard let values = try? JSONSerialization.jsonObject(with: Data(item.text.utf8)) as? [Any],
                  values.count > 4, let caption = values[4] as? String, !caption.isEmpty else { return nil }
            return Danmaku(id: item.id, time: item.time, mode: 7, size: item.size, color: item.color,
                           text: caption, weight: item.weight, sender: item.sender)
        default: return nil
        }
    }
}

/// All moving captions travel at the same pixel velocity, so consecutive entries cannot catch up.
struct CommentLanes {
    private struct Slot {
        let direction: Int
        let openAt: Double
        let clearAt: Double
    }
    private var slots: [Int: Slot] = [:]

    mutating func reserve(mode: Int, time: Double, count: Int, width: Double, speed: Double,
                          duration: Double) -> Int? {
        guard count > 0, speed > 0 else { return nil }
        let direction = mode <= 3 ? -1 : mode == 6 ? 1 : 0
        for i in 0..<count {
            let line = mode == 4 ? count - i - 1 : i
            if let slot = slots[line] {
                let follows = direction != 0 && slot.direction == direction
                if time < (follows ? slot.openAt : slot.clearAt) { continue }
            }
            slots[line] = Slot(direction: direction, openAt: time + (width + 42) / speed,
                               clearAt: time + duration)
            return line
        }
        return nil
    }
}
