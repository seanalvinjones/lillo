import ApplicationServices
import Foundation

/// Notices when the target app has inserted a paste. Posting Command-V only queues
/// the key press, so the Lill waits here before it says "Pasted".
struct NativePasteLanding: Sendable {
    /// Position and length only. The text itself is never read.
    struct Field: Sendable, Equatable {
        var location: Int
        var selected: Int
        var characters: Int?
    }
    static let interval: Duration = .milliseconds(20)
    /// Lets the app draw the text it has just accepted.
    static let settle: Duration = .milliseconds(60)
    /// Many apps expose no text field, or report changes late.
    static let unreadable: Duration = .milliseconds(250)
    static let limit: Duration = .milliseconds(700)

    let before: Field?
    let read: @Sendable () -> Field?

    /// True when the change was seen, false when the wait ended without evidence.
    @discardableResult
    func wait(sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
              now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }) async throws -> Bool {
        guard let before else { try await sleep(Self.unreadable); return false }
        let start = now()
        while start.duration(to: now()) < Self.limit {
            try await sleep(Self.interval)
            if let field = read(), field != before { try await sleep(Self.settle); return true }
        }
        return false
    }

    static func watch(_ pid: Int32) -> Self {
        let read: @Sendable () -> Field? = { field(pid) }
        return Self(before: read(), read: read)
    }

    private static func field(_ pid: Int32) -> Field? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.1)
        guard let focused = attribute(application, kAXFocusedUIElementAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let value = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &range) else { return nil }
        return Field(location: range.location, selected: range.length,
                     characters: (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue)
    }
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}
