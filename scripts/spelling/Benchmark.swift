import Foundation

@main enum Benchmark {
    static func main() {
        let short = "ask kaitlin about get hub and fetch data"
        let labels = "Katelyn GitHub fetchData build_index sam@example.com"
        let nouns = ["Project", "Team", "Notes", "Issue", "File", "Work", "Group", "Build", "Task", "Document"]
        let fields = ["Status", "Owner", "Author", "Description", "Identifier", "Title", "Report", "Summary", "Review", "Details"]
        let extra = nouns.flatMap { noun in fields.map { noun + $0 } }
        let many = labels + " " + extra.prefix(91).joined(separator: " ")
        let paragraph = "Please summarize the changes from yesterday and prepare release notes for the revised build. Include a list of remaining issues and send the notes to kaitlin for review. "
        let cases: [(String, String, String, Int)] = [
            ("first", labels, short, 1),
            ("no-hit", labels, "please summarize the schedule for tomorrow", 1),
            ("ambiguous", "Katelyn Kaitlyn", "kaitlin", 1),
            ("protected", "Shoulder Shroud Letter Change", "should latter changed", 1),
            ("email", labels, "samn@example.com", 1),
            ("ordinary", "Shoulder", "shoulder", 1),
            ("identifier", labels, "fetch data and build index", 1),
            ("late", labels, short, 1),
            ("empty", "", short, 500),
            ("ignored", many, String(repeating: "a", count: 2001), 12),
            ("simple", labels, "open window", 100),
            ("small", labels, short, 20),
            ("small-long", labels, String(repeating: paragraph, count: 11), 1),
            ("medium", labels + " " + extra.prefix(19).joined(separator: " "), paragraph, 2),
            ("dense-short", many, short, 3),
            ("dense-paragraph", many, paragraph, 1),
            ("dense-long", many, String(repeating: paragraph, count: 11), 1),
            ("digits", many, String(repeating: "please review number 1045 tomorrow ", count: 40), 1),
            ("single-number", (1...96).map { "WidgetName\($0)" }.joined(separator: " "), "widgetname1", 60),
            ("single-name", many, "gethub", 60),
            ("unbroken", labels, String(repeating: "a", count: 2000), 1)
        ]
        let filter = CommandLine.arguments.dropFirst()
        for (name, context, text, loops) in cases where filter.isEmpty || filter.contains(name) {
            var output = ""
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<loops { output = NearbySpelling(context).correct(text) }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let cpuElapsed = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
            print(name, Double(elapsed) / Double(loops) / 1e6, output.utf8.count, text.count, Double(cpuElapsed) / Double(loops) / 1e6)
        }
    }
}
