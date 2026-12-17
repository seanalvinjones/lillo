import AppKit
import ApplicationServices

@MainActor
final class NativeAutoSubmit {
    typealias Key = NativeOutputSettings.Submit
    private let frontmost: () -> Int32?
    private let send: (Key, Int32) -> Void
    private let schedule: (@escaping @MainActor () -> Void) -> Void
    private var generation = UUID()
    init(frontmost: @escaping () -> Int32?, send: @escaping (Key, Int32) -> Void,
         schedule: @escaping (@escaping @MainActor () -> Void) -> Void) {
        self.frontmost = frontmost; self.send = send; self.schedule = schedule
    }
    static var live: NativeAutoSubmit {
        NativeAutoSubmit(frontmost: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
            send: { key, pid in
                guard AXIsProcessTrusted(),
                      let down = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: false) else { return }
                let flags: CGEventFlags = key == .commandEnter ? .maskCommand : key == .controlEnter ? .maskControl : []
                down.flags = flags; up.flags = flags
                down.postToPid(pid); up.postToPid(pid)
            }, schedule: { action in
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    action()
                }
            })
    }
    func cancel() { generation = UUID() }
    func enqueue(_ key: Key, destination: Int32) {
        cancel()
        guard key != .off else { return }
        let token = generation
        schedule { [weak self] in
            guard let self, self.generation == token, self.frontmost() == destination else { return }
            self.cancel()
            self.send(key, destination)
        }
    }
}
