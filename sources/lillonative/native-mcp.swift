import SwiftUI

/// The portfolio target deliberately never changes a user's assistant configuration.
struct NativeMCPView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("MCP").font(NativeTypography.section)
                NativeSettingsGroup(title: "Connect an Assistant") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Use the included read-only server with a local MCP client. Replace the path below with the full path to your checkout.")
                        Text("/usr/bin/python3 -I /absolute/path/to/lillo/mcp/lillo.py")
                            .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text("This preview reads only its own completed meetings and dictations. Your assistant may send text to its provider.")
                            .foregroundStyle(.lilloSecondary)
                    }.padding(20)
                }
            }.padding(.horizontal, 28).padding(.top, 56)
        }
    }
}
