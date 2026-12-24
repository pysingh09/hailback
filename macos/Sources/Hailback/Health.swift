import AppKit
import Darwin
import IOKit.ps
import SwiftUI
import UserNotifications

/// Mac health: CPU, memory, disk, battery, heat and uptime, what's using the most, and what to do about it.
/// Checks every 30 s in the background (every 3 s while the Mac Health window is open). A critical problem
/// sends a notification; warnings can too (Settings → Notifications).
@MainActor
final class Health: ObservableObject {
    static let shared = Health()

    enum Level: Int, Comparable { case tip = 0, warning, critical
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    enum Action: Equatable {
        case storage, activityMonitor, battery
        case quit(String)  // an app, by name
    }

    struct Issue: Identifiable, Equatable {
        let id: String  // kind: disk, memory, heat, battery, cpu:<name>, ...
        let level: Level
        let title: String
        let detail: String
        var action: Action? = nil
    }

    /// One app or program, its helper processes added in (like Activity Monitor's app view).
    struct Usage: Identifiable {
        var id: String { name }
        let name: String
        var cpu: Double      // % of one core
        var memory: UInt64   // bytes
        var count: Int
        var isApp: Bool
    }

    struct Battery { let percent: Int; let charging: Bool; let plugged: Bool; let condition: String?; let minutesLeft: Int? }

    @Published private(set) var cpu: Double = 0           // 0...100, whole Mac
    @Published private(set) var cores = ProcessInfo.processInfo.activeProcessorCount
    @Published private(set) var memUsed: UInt64 = 0
    @Published private(set) var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var swapUsed: UInt64 = 0
    @Published private(set) var pressure = 1              // 1 normal, 2 warning, 4 critical
    @Published private(set) var diskFree: Int64 = 0
    @Published private(set) var diskTotal: Int64 = 0
    @Published private(set) var battery: Battery?
    @Published private(set) var thermal = ProcessInfo.ThermalState.nominal
    @Published private(set) var bootTime: Date?
    @Published private(set) var usage: [Usage] = []
    @Published private(set) var claudeChats = (count: 0, memory: UInt64(0))
    @Published private(set) var issues: [Issue] = []
    @Published private(set) var updated: Date?

    var level: Level? { issues.map(\.level).max() }
    var problems: [Issue] { issues.filter { $0.level >= .warning } }

    private var prevTicks: [UInt32]?
    private var hotSince: [String: Date] = [:]  // app name → when it went over 80% CPU
    private var notified: [String: (Level, Date)] = [:]
    private var timer: Timer?
    private var watchers = 0
    private var busy = false

    /// Starts background checks. Call once at launch.
    func start() {
        guard timer == nil else { return }
        schedule(30)
        Task { await check() }
    }

    /// The Mac Health window is showing: check often.
    func watch(_ on: Bool) {
        watchers = max(0, watchers + (on ? 1 : -1))
        schedule(watchers > 0 ? 3 : 30)
        if on { Task { await check() } }
    }

    private func schedule(_ every: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { _ in Task { @MainActor in await Health.shared.check() } }
        timer?.tolerance = every / 5
    }

    func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let procs = await Task.detached(priority: .utility) { Health.processes() }.value
        if let t = Health.cpuTicks() {
            if let p = prevTicks {
                let d = zip(t, p).map { Double($0 &- $1) }
                let total = d.reduce(0, +)
                if total > 0 { cpu = (d[0] + d[1] + d[3]) / total * 100 }
            }
            prevTicks = t
        }
        (memUsed, swapUsed, pressure) = Health.memory()
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
            diskTotal = Int64(v.volumeTotalCapacity ?? 0)
        }
        battery = Health.battery()
        thermal = ProcessInfo.processInfo.thermalState
        bootTime = Health.boot()
        usage = procs.apps
        claudeChats = procs.claude
        updated = Date()
        issues = findIssues()
        alert()
    }

    // MARK: - What needs attention

    private func findIssues() -> [Issue] {
        var out: [Issue] = []
        let gb = 1_073_741_824.0
        // disk
        if diskTotal > 0 {
            let free = Double(diskFree), share = free / Double(diskTotal)
            if free < 5 * gb || share < 0.05 {
                out.append(Issue(id: "disk", level: .critical, title: "Disk almost full",
                                 detail: "Only \(Health.bytes(UInt64(diskFree))) free. Apps can fail to save and the Mac slows down. Free up space now.",
                                 action: .storage))
            } else if free < 20 * gb || share < 0.10 {
                out.append(Issue(id: "disk", level: .warning, title: "Disk space is low",
                                 detail: "\(Health.bytes(UInt64(diskFree))) free. Keep at least 10% free so macOS has room for updates and swap.",
                                 action: .storage))
            }
        }
        // memory
        let biggest = usage.filter(\.isApp).max { $0.memory < $1.memory }
        let quitBig: Action? = biggest.map { .quit($0.name) }
        let bigLine = biggest.map { " \($0.name) uses the most (\(Health.bytes($0.memory)))." } ?? ""
        if pressure >= 4 {
            out.append(Issue(id: "memory", level: .critical, title: "Memory is critically low",
                             detail: "macOS is running out of memory and apps will slow down or freeze. Quit apps you aren't using." + bigLine,
                             action: quitBig ?? .activityMonitor))
        } else if pressure >= 2 {
            out.append(Issue(id: "memory", level: .warning, title: "Memory is tight",
                             detail: "macOS is compressing memory and using \(Health.bytes(swapUsed)) of disk as swap, which slows things down. Quit apps or chats you aren't using." + bigLine,
                             action: quitBig ?? .activityMonitor))
        } else if Double(swapUsed) > 4 * gb {
            out.append(Issue(id: "swap", level: .tip, title: "Swap is high",
                             detail: "\(Health.bytes(swapUsed)) of memory has been moved to disk. Restarting (Apple menu → Restart) clears it if the Mac feels slow."))
        }
        // Claude chats
        if claudeChats.count >= 3, Double(claudeChats.memory) > Double(memTotal) * 0.15 {
            out.append(Issue(id: "claude", level: .tip, title: "\(claudeChats.count) Claude Code chats are running",
                             detail: "Together they use \(Health.bytes(claudeChats.memory)). End the ones you're done with (⇧⌘W in a chat)."))
        }
        // heat
        switch thermal {
        case .critical:
            out.append(Issue(id: "heat", level: .critical, title: "Your Mac is too hot",
                             detail: "macOS is slowing it down hard to cool it. Quit heavy apps, and keep the vents clear and off soft surfaces.",
                             action: .activityMonitor))
        case .serious:
            out.append(Issue(id: "heat", level: .warning, title: "Your Mac is running hot",
                             detail: "macOS is slowing it down to cool it. Check what's using the CPU below.", action: .activityMonitor))
        default: break
        }
        // CPU: an app over 80% of a core for 5 minutes
        let now = Date()
        var hot: Set<String> = []
        for u in usage where u.cpu >= 80 && u.name != "kernel_task" {
            hot.insert(u.name)
            let since = hotSince[u.name] ?? now
            hotSince[u.name] = since
            let mins = Int(now.timeIntervalSince(since) / 60)
            if mins >= 5 {
                out.append(Issue(id: "cpu:" + u.name, level: .warning, title: "\(u.name) is busy for \(mins) min",
                                 detail: "It's using \(Int(u.cpu))% CPU, which drains the battery and heats the Mac. Quit it if it shouldn't be working.",
                                 action: u.isApp ? .quit(u.name) : .activityMonitor))
            }
        }
        hotSince = hotSince.filter { hot.contains($0.key) }
        // battery
        if let b = battery {
            if !b.plugged && b.percent <= 10 {
                out.append(Issue(id: "battery", level: .critical, title: "Battery at \(b.percent)%", detail: "Plug in your Mac now."))
            } else if !b.plugged && b.percent <= 20 {
                out.append(Issue(id: "battery", level: .warning, title: "Battery at \(b.percent)%", detail: "Plug in soon."))
            }
            if let c = b.condition, c != "Good" {
                out.append(Issue(id: "batteryHealth", level: .warning, title: "Battery needs service",
                                 detail: "macOS reports its condition as \(c). It holds less charge than new.", action: .battery))
            }
        }
        // uptime
        if let boot = bootTime, now.timeIntervalSince(boot) > 14 * 86_400 {
            out.append(Issue(id: "uptime", level: .tip, title: "Not restarted for \(Int(now.timeIntervalSince(boot) / 86_400)) days",
                             detail: "A restart clears swap and stuck background processes, and installs waiting updates. Use Apple menu → Restart when it suits you."))
        }
        return out.sorted { $0.level > $1.level }
    }

    /// Notifies once per problem, again when it gets worse, and repeats a critical one hourly while it lasts.
    private func alert() {
        let mode = UserDefaults.standard.string(forKey: Prefs.healthAlerts) ?? "critical"
        let now = Date()
        let current = Set(issues.map(\.id))
        notified = notified.filter { current.contains($0.key) }
        guard mode != "off" else { return }
        for i in issues where i.level == .critical || (i.level == .warning && mode == "all") {
            if let (lvl, at) = notified[i.id], lvl >= i.level, !(i.level == .critical && now.timeIntervalSince(at) > 3600) { continue }
            notified[i.id] = (i.level, now)
            let c = UNMutableNotificationContent()
            c.title = "Mac health: " + i.title
            c.body = i.detail
            c.userInfo = ["health": true]
            if i.level == .critical || !Prefs.inQuietHours() { c.sound = .default }
            if i.level == .critical { c.interruptionLevel = .timeSensitive }
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "health-" + i.id, content: c, trigger: nil))
            Store.log("health alert: \(i.id) \(i.level)")
        }
    }

    func perform(_ a: Action) {
        switch a {
        case .storage: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
        case .battery: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
        case .activityMonitor:
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                               configuration: NSWorkspace.OpenConfiguration())
        case .quit(let name):
            let apps = NSWorkspace.shared.runningApplications.filter { $0.localizedName == name && $0.activationPolicy == .regular }
            guard !apps.isEmpty else { return }
            let a = NSAlert()
            a.messageText = "Quit \(name)?"
            a.informativeText = "It's asked to quit normally, so it can ask you to save first."
            a.addButton(withTitle: "Quit"); a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn {
                apps.forEach { $0.terminate() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { await Health.shared.check() } }
            }
        }
    }

    static func canQuit(_ name: String) -> Bool {
        name != "Hailback" && NSWorkspace.shared.runningApplications.contains { $0.localizedName == name && $0.activationPolicy == .regular }
    }

    // MARK: - Readings

    nonisolated static func cpuTicks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) }
        }
        guard r == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]  // user, system, idle, nice
    }

    /// Used memory as Activity Monitor counts it (app + wired + compressed), swap used, and macOS's memory pressure level.
    nonisolated static func memory() -> (UInt64, UInt64, Int) {
        var vm = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) }
        }
        var page: vm_size_t = 0
        host_page_size(mach_host_self(), &page)
        var used: UInt64 = 0
        if r == KERN_SUCCESS {
            let app = UInt64(vm.internal_page_count) &- UInt64(vm.purgeable_count)
            used = (app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * UInt64(page)
        }
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        var level: Int32 = 1, lsize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &lsize, nil, 0)
        return (used, swap.xsu_used, Int(level))
    }

    nonisolated static func boot() -> Date? {
        var tv = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec))
    }

    nonisolated static func battery() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let left = d[kIOPSTimeToEmptyKey] as? Int
            return Battery(percent: cur * 100 / max, charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           plugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                           condition: d[kIOPSBatteryHealthKey] as? String, minutesLeft: (left ?? -1) > 0 ? left : nil)
        }
        return nil
    }

    /// Running programs grouped by app (helpers count toward their app), biggest first; and the Claude Code chats.
    nonisolated static func processes() -> (apps: [Usage], claude: (count: Int, memory: UInt64)) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Aceo", "pid=,pcpu=,rss=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return ([], (0, 0)) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var apps: [Int32: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            if let n = a.localizedName { apps[a.processIdentifier] = n }
        }
        var groups: [String: Usage] = [:]
        var claude = (count: 0, memory: UInt64(0))
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = Int32(f[0]), let cpu = Double(f[1]), let rss = UInt64(f[2]) else { continue }
            let comm = String(f[3])
            let mem = rss * 1024
            if comm == "claude" { claude.count += 1; claude.memory += mem }
            var name = apps[pid] ?? comm
            if let r = name.range(of: " Helper") { name = String(name[..<r.lowerBound]) }  // "Google Chrome Helper (Renderer)" → Google Chrome
            if comm == "claude" { name = "Claude Code chats" }
            var g = groups[name] ?? Usage(name: name, cpu: 0, memory: 0, count: 0, isApp: false)
            g.cpu += cpu; g.memory += mem; g.count += 1
            if apps[pid] != nil { g.isApp = true }
            groups[name] = g
        }
        return (Array(groups.values), claude)
    }

    nonisolated static func bytes(_ b: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .memory)
    }
}

extension Notification.Name { static let openHealth = Notification.Name("hailback.openHealth") }

// MARK: - Mac Health window

struct HealthView: View {
    @ObservedObject var h = Health.shared
    @State private var sortByCPU = false

    var body: some View {
        Page {
                summary
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    Gauge3(title: "CPU", value: h.cpu / 100, text: "\(Int(h.cpu.rounded()))%",
                           note: "\(h.cores) cores", level: h.cpu > 85 ? .warning : nil, icon: "cpu")
                    Gauge3(title: "Memory", value: Double(h.memUsed) / Double(max(h.memTotal, 1)),
                           text: "\(Health.bytes(h.memUsed)) of \(Health.bytes(h.memTotal))",
                           note: "Pressure: " + (h.pressure >= 4 ? "critical" : h.pressure >= 2 ? "high" : "normal") + (h.swapUsed > 0 ? " · swap \(Health.bytes(h.swapUsed))" : ""),
                           level: h.pressure >= 4 ? .critical : h.pressure >= 2 ? .warning : nil, icon: "memorychip")
                    Gauge3(title: "Disk", value: h.diskTotal > 0 ? 1 - Double(h.diskFree) / Double(h.diskTotal) : 0,
                           text: "\(Health.bytes(UInt64(max(h.diskFree, 0)))) free", note: "of \(Health.bytes(UInt64(max(h.diskTotal, 0))))",
                           level: h.issues.first { $0.id == "disk" }?.level, icon: "internaldrive")
                    if let b = h.battery {
                        Gauge3(title: "Battery", value: Double(b.percent) / 100, text: "\(b.percent)%",
                               note: (b.charging ? "Charging" : b.plugged ? "Plugged in" : b.minutesLeft.map { "\($0 / 60)h \($0 % 60)m left" } ?? "On battery")
                                   + (b.condition.map { " · \($0)" } ?? ""),
                               level: h.issues.first { $0.id == "battery" || $0.id == "batteryHealth" }?.level, icon: "battery.75percent", fillIsGood: true)
                    }
                    Gauge3(title: "Temperature", value: nil, text: heat, note: "From macOS's own heat level",
                           level: h.thermal == .critical ? .critical : h.thermal == .serious ? .warning : nil, icon: "thermometer.medium")
                    Gauge3(title: "Up for", value: nil, text: uptime, note: "Since the last restart",
                           level: nil, icon: "clock")
                }
                if !h.issues.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("What to do")
                        ForEach(h.issues) { IssueRow(issue: $0) }
                    }
                }
                usageTable
        }
        .background(WindowLook())
        .toolbarBackground(Look.surface, for: .windowToolbar).toolbarBackground(.visible, for: .windowToolbar)
        .frame(minWidth: 560, minHeight: 520)
        .onAppear { h.watch(true) }
        .onDisappear { h.watch(false) }
    }

    private var summary: some View {
        let n = h.problems.count
        let (icon, color, title): (String, Color, String) =
            h.level == .critical ? ("exclamationmark.octagon.fill", Look.bad, n == 1 ? "1 problem needs attention now" : "\(n) problems need attention now")
            : h.level == .warning ? ("exclamationmark.triangle.fill", Look.needs, n == 1 ? "1 thing to look at" : "\(n) things to look at")
            : ("checkmark.seal.fill", Look.works, "Your Mac is healthy")
        return HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.weight(.semibold))
                Text(h.updated.map { "Checked \($0.formatted(date: .omitted, time: .standard))" } ?? "Checking…")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Activity Monitor") { h.perform(.activityMonitor) }
        }
    }

    private var usageTable: some View {
        let rows = h.usage.sorted { sortByCPU ? $0.cpu > $1.cpu : $0.memory > $1.memory }.prefix(10)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Using the most")
                Spacer()
                Segments(pick: $sortByCPU, choices: [(false, "Memory"), (true, "CPU")])
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, u in
                    HStack {
                        Text(u.name).lineLimit(1)
                        if u.count > 1 { Text("\(u.count)").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text("\(Int(u.cpu.rounded()))% CPU").monospacedDigit().foregroundStyle(sortByCPU ? .primary : .secondary)
                            .frame(width: 80, alignment: .trailing)
                        Text(Health.bytes(u.memory)).monospacedDigit().foregroundStyle(sortByCPU ? .secondary : .primary)
                            .frame(width: 80, alignment: .trailing)
                        Button("Quit") { h.perform(.quit(u.name)) }
                            .controlSize(.small).opacity(Health.canQuit(u.name) ? 1 : 0).disabled(!Health.canQuit(u.name))
                    }
                    .padding(.horizontal, 12).frame(height: 36)
                    .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Look.hairline).frame(height: 1) } }
                }
            }
            .background(RoundedRectangle(cornerRadius: Look.box, style: .continuous).fill(Look.card))
            .overlay(RoundedRectangle(cornerRadius: Look.box, style: .continuous).strokeBorder(Look.hairline))
            Text("Apps include their helper processes. CPU is % of one core, as in Activity Monitor.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var heat: String {
        switch h.thermal {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Too hot"
        @unknown default: return "Unknown"
        }
    }

    private var uptime: String {
        guard let b = h.bootTime else { return "—" }
        let s = Int(Date().timeIntervalSince(b))
        return s >= 86_400 ? "\(s / 86_400) d \(s % 86_400 / 3600) h" : "\(s / 3600) h \(s % 3600 / 60) m"
    }
}

private struct Gauge3: View {
    let title: String
    let value: Double?
    let text: String
    let note: String
    let level: Health.Level?
    let icon: String
    var fillIsGood = false

    var body: some View {
        let tint: Color = level == .critical ? Look.bad : level == .warning ? Look.needs : fillIsGood ? Look.worksDot : Look.newsDot
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
            Text(text).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(level == nil ? Color.primary : tint)
            if let v = value { Bar(value: v, color: tint) }
            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Look.box).fill(Look.card))
        .overlay(RoundedRectangle(cornerRadius: Look.box).strokeBorder(level == nil ? Look.hairline : tint.opacity(0.5)))
    }
}

/// A thin level bar.
private struct Bar: View {
    let value: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Look.raised)
                Capsule().fill(color).frame(width: max(5, g.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 5).accessibilityHidden(true)  // the number above says it
    }
}

private struct IssueRow: View {
    let issue: Health.Issue
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: issue.level == .critical ? "exclamationmark.octagon.fill" : issue.level == .warning ? "exclamationmark.triangle.fill" : "lightbulb")
                .foregroundStyle(issue.level == .critical ? Look.bad : issue.level == .warning ? Look.needs : Look.muted)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title).font(.body.weight(.medium))
                Text(issue.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let a = issue.action, label(a) != nil {
                Button(label(a)!) { Health.shared.perform(a) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Look.box).fill(Look.card))
        .overlay(RoundedRectangle(cornerRadius: Look.box).strokeBorder(Look.hairline))
    }

    private func label(_ a: Health.Action) -> String? {
        switch a {
        case .storage: return "Free Up Space…"
        case .activityMonitor: return "Activity Monitor"
        case .battery: return "Battery Settings"
        case .quit(let n): return Health.canQuit(n) ? "Quit \(n)…" : nil
        }
    }
}

/// Opens the Mac Health window (menu item, sidebar note, notification click).
struct HealthMenuButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Mac Health") { openWindow(id: "health"); NSApp.activate(ignoringOtherApps: true) }
            .keyboardShortcut("h", modifiers: [.command, .shift])
    }
}

/// A one-line note under the chat list while something needs attention.
struct HealthNote: View {
    @ObservedObject var h = Health.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if let top = h.problems.first {
            Button { openWindow(id: "health") } label: {
                Label(h.problems.count > 1 ? "\(top.title) +\(h.problems.count - 1)" : top.title,
                      systemImage: top.level == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .font(.caption).lineLimit(1)
                    .foregroundStyle(top.level == .critical ? Look.bad : Look.needs)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8).padding(.top, 6)
            .help("Mac Health (⇧⌘H)")
        }
    }
}
