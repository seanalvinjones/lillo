import Foundation

public struct Shortcut: Sendable, Equatable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Self(rawValue: 1)
        public static let option = Self(rawValue: 2)
        public static let control = Self(rawValue: 4)
        public static let shift = Self(rawValue: 8)
        public static let fn = Self(rawValue: 16)
    }
    public let key: UInt16?
    public let modifiers: Modifiers
    public init?(_ value: String) {
        var mods: Modifiers = []
        var key: UInt16?
        let codes: [String: UInt16] = ["space":49,"escape":53,"return":36,"enter":36,"tab":48,"home":115,"end":119,"forwarddelete":117,"delete":51,"left":123,"right":124,"down":125,"up":126,"pageup":116,"pagedown":121,"a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,"n":45,"m":46]
        for part in value.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "super": mods.insert(.command)
            case "alt", "option": mods.insert(.option)
            case "ctrl", "control": mods.insert(.control)
            case "shift": mods.insert(.shift)
            case "fn": mods.insert(.fn)
            default:
                guard key == nil, let code = codes[part] else { return nil }
                key = code
            }
        }
        guard key != nil || !mods.isEmpty else { return nil }
        self.key = key; modifiers = mods
    }
    public func matches(key: UInt16?, modifiers: Modifiers) -> Bool {
        self.key == key && self.modifiers == modifiers
    }
}

public struct HoldShortcut: Sendable {
    public enum Action: Sendable, Equatable { case start, stop }
    public let shortcut: Shortcut
    public private(set) var held = false
    public init(_ shortcut: Shortcut) { self.shortcut = shortcut }
    public mutating func update(key: UInt16?, down: Bool, modifiers: Shortcut.Modifiers, repeatKey: Bool = false) -> Action? {
        if repeatKey { return nil }
        if !held, down, shortcut.matches(key: key, modifiers: modifiers) { held = true; return .start }
        if held, (!down && key != nil && key == shortcut.key || !modifiers.isSuperset(of: shortcut.modifiers)) {
            held = false; return .stop
        }
        return nil
    }
    public mutating func reset() { held = false }
}

/// Recording intent is independent of the physical key: a quick double tap
/// latches recording, while an ordinary held press still ends on release.
public struct DictationGesture: Sendable {
    public var holdToTalk = true
    public private(set) var active = false
    public private(set) var latched = false
    public private(set) var releaseDeadline: TimeInterval?
    private var pressedAt: TimeInterval?
    private let quickTapDuration: TimeInterval
    private let doubleTapInterval: TimeInterval
    public init(quickTapDuration: TimeInterval = 0.25, doubleTapInterval: TimeInterval = 0.5) {
        self.quickTapDuration = quickTapDuration
        self.doubleTapInterval = doubleTapInterval
    }
    public mutating func press(at time: TimeInterval) -> HoldShortcut.Action? {
        if latched || (!holdToTalk && active) { reset(); return .stop }
        if active, let deadline = releaseDeadline, time <= deadline {
            releaseDeadline = nil; latched = true; pressedAt = time; return nil
        }
        guard !active else { return nil }
        active = true; latched = !holdToTalk; pressedAt = time
        return .start
    }
    public mutating func release(at time: TimeInterval) -> HoldShortcut.Action? {
        guard active, !latched, holdToTalk else { return nil }
        if let pressedAt, time - pressedAt <= quickTapDuration {
            releaseDeadline = time + doubleTapInterval
            return nil
        }
        reset(); return .stop
    }
    public mutating func advance(to time: TimeInterval) -> HoldShortcut.Action? {
        guard let deadline = releaseDeadline, time >= deadline else { return nil }
        reset(); return .stop
    }
    public mutating func reset() {
        active = false; latched = false; releaseDeadline = nil; pressedAt = nil
    }
}
