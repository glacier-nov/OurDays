// macOS Foundation only. No application views, UIKit, disk cache reset or signing.
import Darwin
import Foundation

private struct Stamp: Encodable {
    let seconds: Double
    let cpuSeconds: Double
    let rssBytes: UInt64?
    let peakRSSBytes: Int64

    init() {
        seconds = ProcessInfo.processInfo.systemUptime
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        cpuSeconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        peakRSSBytes = Int64(usage.ru_maxrss)
        var info = mach_task_basic_info()
        let capacity = MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        rssBytes = status == KERN_SUCCESS ? UInt64(info.resident_size) : nil
    }
}

private struct Query: Encodable {
    let text: String
    let start, end: Stamp
    let identifiers: [String]
    let topCity, topMatch: String?
}

private struct Pass: Encodable {
    let language: String
    let begin, systemReady, dataRead, ready: Stamp
    let zones: Int
    let queries: [Query]
}

private func systemIndex(_ language: AppLanguage) -> ZoneSearchIndex {
    let zones = CalendarDisplayPreferences().selectableZones(TimeZone.knownTimeZoneIdentifiers)
    return ZoneSearchIndex(zones: zones, language: language)
}

private func readTable() throws -> String {
    try String(contentsOfFile: "OurDays/Resources/ZoneCities.tsv", encoding: .utf8)
}

private func run(_ language: AppLanguage) throws -> Pass {
    let date = Date(timeIntervalSince1970: 1_767_225_600)
    let begin = Stamp()
    let system = systemIndex(language)
    let systemReady = Stamp()
    let data = try readTable()
    let dataRead = Stamp()
    let full = system.addingCities(data)
    let ready = Stamp()
    let terms = ["北京", "上海", "海口", "杭州", "Shanghai", "shang", "aidingbao", "Edinburgh",
                 "London", "伦敦", "Asia/Shanghai", "UTC+8", "UTC+05:45", "zzzznoresult",
                 "s", "sh", "sha", "sh", "s", "", "Cambridge", "Mumbai", "愛丁堡"]
    let queries = terms.map { text -> Query in
        let start = Stamp()
        let rows = full.results(for: text, at: date)
        let end = Stamp()
        return Query(text: text, start: start, end: end, identifiers: rows.map(\.id),
                     topCity: rows.first?.city, topMatch: rows.first?.match)
    }
    withExtendedLifetime((system, full)) {}
    return Pass(language: language.rawValue, begin: begin, systemReady: systemReady,
                dataRead: dataRead, ready: ready, zones: system.sections.flatMap(\.rows).count,
                queries: queries)
}

private struct Iteration: Encodable {
    let pass: Pass
    let afterPool: Stamp
}

private struct Cancellation: Encodable {
    let start, requested, returned: Stamp
    let cancelled: Bool
}

private struct Report: Encodable {
    var iterations: [Iteration] = []
    var cancellation: Cancellation?
}

@main
enum MeasureIndex {
    static func main() async throws {
        if CommandLine.arguments.contains("--generate") {
            _ = systemIndex(.chinese).addingCities(try readTable())
            return
        }
        var report = Report()
        for language in [AppLanguage.chinese, .chinese, .english, .chinese] {
            let pass = try autoreleasepool { try run(language) }
            report.iterations.append(Iteration(pass: pass, afterPool: Stamp()))
        }
        // Isolate a mid-build cancellation. The view also discards the returned
        // value on cancellation; the command measures only the worker's latency.
        let system = systemIndex(.chinese)
        let data = try readTable()
        let entered = DispatchSemaphore(value: 0)
        let worker = Task.detached(priority: .userInitiated) { () -> (Stamp, Bool, ZoneSearchIndex) in
            let start = Stamp()
            entered.signal()
            let index = system.addingCities(data)
            return (start, Task.isCancelled, index)
        }
        entered.wait()
        try await Task.sleep(nanoseconds: 50_000_000)
        let requested = Stamp()
        worker.cancel()
        let result = await worker.value
        report.cancellation = Cancellation(start: result.0, requested: requested, returned: Stamp(),
                                           cancelled: result.1)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }
}
