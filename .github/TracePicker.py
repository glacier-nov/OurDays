"""Add timing markers only to the simulator validation checkout."""
from pathlib import Path
src = Path('OurDays/Views/Settings/DualZoneSettingsView.swift')
code = src.read_text()
def before(anchor, text):
    global code
    assert code.count(anchor) == 1, anchor
    code = code.replace(anchor, text + '\n' + anchor)
before('            systemIndex = nil', '''            tracePicker("open")
            // Simulate changes before indexing only in the pending-query test.
            if ProcessInfo.processInfo.arguments.contains("--probe-early") { query = "Edinburgh" }
            defer { tracePicker("end cancelled=\\(Task.isCancelled)") }''')
before('            systemIndex = system', '            if ProcessInfo.processInfo.arguments.contains("--probe-early") { query = "北京" }\n            tracePicker("system")')
before('            searchIndex = complete', '            tracePicker("full")')
before('        .searchFocused($searchFocused)', '''        .onChange(of: query) { _, value in tracePicker("input \\(value)") }
        .onDisappear { tracePicker("exit") }
        .task {
            var prior = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                if now - prior > 0.35 { tracePicker("gap \\(now - prior)") }
                prior = now
            }
        }''')
before('            results = matches','            tracePicker("results \\(query) \\(matches.count)")')
code += r"""
// Debug simulator only. All test queries are fixed synthetic strings.
@MainActor private func tracePicker(_ event: String) {
    let info = ProcessInfo.processInfo
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("JointPickerTrace-\(info.processIdentifier).txt")
    let line = "\(Date().timeIntervalSince1970)\t\(info.systemUptime)\t\(event)\n"
    if !FileManager.default.fileExists(atPath: url.path) {
        try? Data(line.utf8).write(to: url)
    } else if let f = try? FileHandle(forWritingTo: url) {
        defer { try? f.close() }
        _ = try? f.seekToEnd()
        try? f.write(contentsOf: Data(line.utf8))
    }
}
"""
src.write_text(code)
