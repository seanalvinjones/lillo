import Foundation
import Testing
@testable import LilloNative

struct RequestedUIContractTests {
    private func source(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("sources/lillonative/" + name), encoding: .utf8)
    }

    @Test func meetingSurfacesUseSharedDisclosureEditableDetailAndDeleteWithoutNotes() throws {
        let app = try source("native-app.swift")
        let native = try source("native-meeting-views.swift")
        let legacy = try source("native-original-meetings.swift")
        #expect(app.contains("NativeMeetingDisclosure"))
        #expect(native.contains("NativeMeetingDetailHeader"))
        #expect(legacy.contains("OriginalMeetingDetailHeader"))
        #expect(native.contains("meetings.delete(record)"))
        #expect(legacy.contains("model.delete(record)"))
        #expect(!native.contains("Text(\"Notes\")"))
        #expect(!legacy.contains("Text(\"Notes\")"))
    }

    @Test func workspaceHasContentFadesPointersOpaqueLightModeAndAccentSidebar() throws {
        let workspace = try source("native-workspace.swift")
        let design = try source("native-design.swift")
        let app = try source("native-app.swift")
        #expect(workspace.contains("NativeContentFade"))
        #expect(design.contains("NativePointerCursor"))
        #expect(workspace.contains("scheme == .light ? 100 : appearance.windowOpacity"))
        #expect(app.contains("colorScheme == .light ? 100 : appearance.windowOpacity"))
        #expect(workspace.contains("NativePalette.text(.light).opacity"))
    }
}
