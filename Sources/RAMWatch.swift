import AppKit
import Darwin

private final class TemperatureReader {
    private typealias Create = @convention(c) (CFAllocator?) -> UnsafeRawPointer?
    private typealias Match = @convention(c) (UnsafeRawPointer, CFDictionary) -> Void
    private typealias Services = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFArray>?
    private typealias Property = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias Event = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeRawPointer?
    private typealias Value = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private let library: UnsafeMutableRawPointer
    private let client: UnsafeRawPointer
    private let services: CFArray
    private let sensors: [(UnsafeRawPointer, String)]
    private let copyEvent: Event
    private let floatValue: Value

    init?() {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let createAddress = dlsym(library, "IOHIDEventSystemClientCreate"),
              let matchingAddress = dlsym(library, "IOHIDEventSystemClientSetMatching"),
              let servicesAddress = dlsym(library, "IOHIDEventSystemClientCopyServices"),
              let propertyAddress = dlsym(library, "IOHIDServiceClientCopyProperty"),
              let eventAddress = dlsym(library, "IOHIDServiceClientCopyEvent"),
              let valueAddress = dlsym(library, "IOHIDEventGetFloatValue"),
              let client = unsafeBitCast(createAddress, to: Create.self)(nil) else {
            dlclose(library)
            return nil
        }
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        unsafeBitCast(matchingAddress, to: Match.self)(client, matching)
        guard let services = unsafeBitCast(servicesAddress, to: Services.self)(client)?.takeRetainedValue() else {
            Unmanaged<AnyObject>.fromOpaque(client).release()
            dlclose(library)
            return nil
        }
        let property = unsafeBitCast(propertyAddress, to: Property.self)
        self.library = library
        self.client = client
        self.services = services
        self.copyEvent = unsafeBitCast(eventAddress, to: Event.self)
        self.floatValue = unsafeBitCast(valueAddress, to: Value.self)
        self.sensors = (0..<CFArrayGetCount(services)).compactMap { index in
            guard let sensor = CFArrayGetValueAtIndex(services, index),
                  let name = property(sensor, "Product" as CFString)?.takeRetainedValue() as? String else { return nil }
            return (sensor, name)
        }
    }

    deinit {
        Unmanaged<AnyObject>.fromOpaque(client).release()
        dlclose(library)
    }

    func read() -> [(name: String, celsius: Double)] {
        let temperatureType: Int64 = 15
        return sensors.compactMap { sensor, name in
            guard let event = copyEvent(sensor, temperatureType, 0, 0) else { return nil }
            defer { Unmanaged<AnyObject>.fromOpaque(event).release() }
            let value = floatValue(event, Int32(temperatureType) << 16)
            guard value.isFinite, (10...125).contains(value) else { return nil }
            return (name, value)
        }
    }
}

private let gibibyte = Double(1 << 30)
private let mebibyte = Double(1 << 20)

private func memoryLabel(_ bytes: UInt64) -> String {
    if Double(bytes) < gibibyte {
        return String(format: "%.0f MiB", Double(bytes) / mebibyte)
    }
    return String(format: "%.1f GiB", Double(bytes) / gibibyte)
}

private func readSysctl<Value>(_ name: String, into value: inout Value) -> Bool {
    var size = MemoryLayout<Value>.size
    return withUnsafeMutableBytes(of: &value) { bytes in
        sysctlbyname(name, bytes.baseAddress, &size, nil, 0) == 0 && size == bytes.count
    }
}

private struct MemorySnapshot {
    let total: UInt64
    let unused: UInt64
    let fileBacked: UInt64
    let anonymous: UInt64
    let wired: UInt64
    let compressed: UInt64
    let active: UInt64
    let inactive: UInt64
    let speculative: UInt64
    let purgeable: UInt64
    let uncompressedEquivalent: UInt64
    let swapReads: UInt64
    let swapWrites: UInt64
    let swapUsed: UInt64?
    let swapCapacity: UInt64?
    let pressure: String?

    var available: UInt64 { min(total, unused + fileBacked) }

    static func read() -> Self? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(getpagesize())
        var swap = xsw_usage()
        var pressureLevel: Int32 = 0
        let pressureLabels: [Int32: String] = [1: "Normal", 2: "Elevated", 4: "Critical"]
        let pressure = readSysctl("kern.memorystatus_vm_pressure_level", into: &pressureLevel)
            ? pressureLabels[pressureLevel] : nil
        let swapUsed = readSysctl("vm.swapusage", into: &swap) ? swap.xsu_used : nil
        let unusedPages = stats.free_count - min(stats.free_count, stats.speculative_count)
        return Self(
            total: ProcessInfo.processInfo.physicalMemory,
            unused: UInt64(unusedPages) * pageSize,
            fileBacked: UInt64(stats.external_page_count) * pageSize,
            anonymous: UInt64(stats.internal_page_count) * pageSize,
            wired: UInt64(stats.wire_count) * pageSize,
            compressed: UInt64(stats.compressor_page_count) * pageSize,
            active: UInt64(stats.active_count) * pageSize,
            inactive: UInt64(stats.inactive_count) * pageSize,
            speculative: UInt64(stats.speculative_count) * pageSize,
            purgeable: UInt64(stats.purgeable_count) * pageSize,
            uncompressedEquivalent: stats.total_uncompressed_pages_in_compressor * pageSize,
            swapReads: stats.swapins * pageSize,
            swapWrites: stats.swapouts * pageSize,
            swapUsed: swapUsed,
            swapCapacity: swapUsed == nil ? nil : swap.xsu_total,
            pressure: pressure
        )
    }
}

private struct ProcessMemory {
    let pid: pid_t
    let name: String
    let executable: String?
    let footprint: UInt64
    let resident: UInt64
    let startedAt: UInt64
    let cpuTicks: UInt64

    var appBundle: String? {
        guard let executable else { return nil }
        // An embedded helper can itself be an app bundle. Attribute it to the
        // outer bundle, including Chrome's renderer and GPU helpers.
        let components = NSString(string: executable).pathComponents
        if components.contains(where: { $0.hasSuffix(".code_sign_clone") }),
           let registered = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path,
           registered.lowercased().hasSuffix(".app") {
            return registered
        }
        guard let index = components.indices.dropLast().first(where: {
            components[$0].lowercased().hasSuffix(".app") && components[$0 + 1] == "Contents"
        }) else { return nil }
        return NSString.path(withComponents: Array(components[...index]))
    }

    static func readAll() -> [Self] {
        let estimatedCount = Int(proc_listallpids(nil, 0))
        guard estimatedCount > 0 else { return [] }
        var pids = Array(repeating: pid_t(0), count: estimatedCount + 256)
        let count = pids.withUnsafeMutableBytes {
            Int(proc_listallpids($0.baseAddress, Int32($0.count)))
        }
        guard count > 0 else { return [] }

        return pids.prefix(count).compactMap { pid in
            guard pid > 0 else { return nil }
            var usage = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard result == 0, usage.ri_phys_footprint > 0 else { return nil }

            var pathBuffer = [UInt8](repeating: 0, count: 4096)
            let pathLength = pathBuffer.withUnsafeMutableBytes {
                Int(proc_pidpath(pid, $0.baseAddress, UInt32($0.count)))
            }
            let executable = pathLength > 0
                ? String(decoding: pathBuffer.prefix { $0 != 0 }, as: UTF8.self)
                : nil
            var nameBuffer = [UInt8](repeating: 0, count: 256)
            let nameLength = nameBuffer.withUnsafeMutableBytes {
                Int(proc_name(pid, $0.baseAddress, UInt32($0.count)))
            }
            let name = executable.map { NSString(string: $0).lastPathComponent }
                ?? (nameLength > 0
                    ? String(decoding: nameBuffer.prefix { $0 != 0 }, as: UTF8.self)
                    : "Process")
            return Self(pid: pid, name: name, executable: executable,
                        footprint: usage.ri_phys_footprint, resident: usage.ri_resident_size,
                        startedAt: usage.ri_proc_start_abstime,
                        cpuTicks: usage.ri_user_time + usage.ri_system_time)
        }.sorted { $0.footprint > $1.footprint }
    }

    var detail: String {
        "\(name) (\(pid))   \(memoryLabel(footprint)) footprint · \(memoryLabel(resident)) resident"
    }
}

private struct AppMemory {
    let id: String
    let name: String
    let processes: [ProcessMemory]
    let footprint: UInt64

    var label: String {
        let count = processes.count == 1 ? "1 process" : "\(processes.count) processes"
        return "\(name)   \(memoryLabel(footprint)) · \(count)"
    }

    static func group(_ processes: [ProcessMemory]) -> [Self] {
        var byApp: [String: [ProcessMemory]] = [:]
        var names: [String: String] = [:]
        for process in processes {
            let key: String
            let name: String
            if let bundle = process.appBundle {
                key = bundle
                name = NSString(string: NSString(string: bundle).lastPathComponent).deletingPathExtension
            } else if let executable = process.executable {
                key = executable
                name = process.name == "MercuryPosterExtension" && executable.contains(".simruntime/")
                    ? "MercuryPosterExtension (iOS Simulator)" : process.name
            } else {
                key = String(process.pid)
                name = process.name
            }
            byApp[key, default: []].append(process)
            names[key] = name
        }
        return byApp.map { key, members in
            Self(id: key, name: names[key] ?? key, processes: members,
                 footprint: members.reduce(0) { $0 + $1.footprint })
        }.sorted { $0.footprint > $1.footprint }
    }
}

private struct AppSample {
    let time: TimeInterval
    let apps: [AppMemory]
    let byPID: [pid_t: UInt64]
    let byApp: [String: UInt64]
    let cpuByApp: [String: Double]
    let clockTick: UInt64

    static func read(previous: Self? = nil) -> Self {
        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/top")
        command.arguments = ["-l", "1", "-F", "-R", "-stats", "pid,cmprs"]
        command.environment = ["LC_ALL": "C"]
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice

        var byPID: [pid_t: UInt64] = [:]
        if (try? command.run()) != nil {
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            if command.terminationStatus == 0 {
                byPID = parse(String(decoding: output, as: UTF8.self))
            }
        }

        let apps = AppMemory.group(ProcessMemory.readAll())
        var byApp: [String: UInt64] = [:]
        for app in apps {
            let readings = app.processes.compactMap { byPID[$0.pid] }
            if !readings.isEmpty {
                byApp[app.id] = readings.reduce(0, +)
            }
        }
        let clockTick = mach_absolute_time()
        let elapsed = previous.map { clockTick - $0.clockTick } ?? 0
        return Self(time: ProcessInfo.processInfo.systemUptime, apps: apps, byPID: byPID, byApp: byApp,
                    cpuByApp: cpuPercentages(apps, since: previous?.apps ?? [], elapsed: elapsed), clockTick: clockTick)
    }

    static func cpuPercentages(_ apps: [AppMemory], since previous: [AppMemory], elapsed: UInt64) -> [String: Double] {
        guard elapsed > 0 else { return [:] }
        let prior = Dictionary(uniqueKeysWithValues: previous.flatMap(\.processes).map { ($0.pid, $0) })
        var totals: [String: Double] = [:]
        for app in apps {
            for process in app.processes {
                guard let old = prior[process.pid], old.startedAt == process.startedAt,
                      process.cpuTicks >= old.cpuTicks else { continue }
                totals[app.id, default: 0] += 100 * Double(process.cpuTicks - old.cpuTicks) / Double(elapsed)
            }
        }
        return totals
    }

    private static func parse(_ output: String) -> [pid_t: UInt64] {
        var readings: [pid_t: UInt64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let columns = line.split(whereSeparator: \.isWhitespace)
            guard columns.count == 2, let pid = pid_t(columns[0]) else { continue }
            let size = columns[1].trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            let units: [Character: UInt64] = ["B": 1, "K": 1 << 10, "M": 1 << 20, "G": 1 << 30, "T": 1 << 40]
            guard let suffix = size.last, let scale = units[suffix],
                  let number = Double(size.dropLast()), number.isFinite, number >= 0,
                  number * Double(scale) < Double(Int64.max) else { continue }
            readings[pid] = UInt64(number * Double(scale))
        }
        return readings
    }
}

private struct CompressionHistory {
    private var history: [(time: TimeInterval, values: [String: UInt64])] = []

    mutating func record(_ sample: AppSample) {
        guard !sample.byApp.isEmpty else { return }
        history.append((sample.time, sample.byApp))
        history.removeAll { sample.time - $0.time > 30 * 60 }
    }

    func trend(for app: AppMemory, sample: AppSample) -> (difference: Int64, seconds: Int)? {
        guard let current = sample.byApp[app.id] else { return nil }
        let cutoff = sample.time - 5 * 60
        guard let previous = history.first(where: {
            $0.time >= cutoff && sample.time - $0.time >= 45 && $0.values[app.id] != nil
        }), let earlier = previous.values[app.id] else { return nil }
        return (Int64(current) - Int64(earlier), Int(sample.time - previous.time))
    }

    func peak(for app: AppMemory) -> UInt64? {
        history.compactMap { $0.values[app.id] }.max()
    }
}

private func cpuLabel(_ percent: Double) -> String {
    String(format: "%.1f%% CPU", percent)
}

private func appLabel(_ app: AppMemory, sample: AppSample?, history: CompressionHistory) -> String {
    let cpu = sample?.cpuByApp[app.id].map(cpuLabel) ?? "CPU unavailable"
    guard let sample, let compressed = sample.byApp[app.id] else {
        return "\(app.label) · compressed unavailable · \(cpu)"
    }
    let observed = app.processes.filter { sample.byPID[$0.pid] != nil }.count
    let partial = observed < app.processes.count ? " (partial)" : ""
    let base = "\(app.label) · \(memoryLabel(compressed)) compressed\(partial) · \(cpu)"
    guard let trend = history.trend(for: app, sample: sample), trend.difference.magnitude >= 1 << 20 else {
        return base
    }
    let sign = trend.difference > 0 ? "+" : "−"
    let duration = trend.seconds < 60 ? "\(trend.seconds)s" : "\(Int((Double(trend.seconds) / 60).rounded()))m"
    return "\(base) · \(sign)\(memoryLabel(trend.difference.magnitude))/\(duration)"
}

private func memoryRows(_ snapshot: MemorySnapshot) -> [String] {
    [
        "Estimated available   \(memoryLabel(snapshot.available)) of \(memoryLabel(snapshot.total))",
        "Unused RAM   \(memoryLabel(snapshot.unused))",
        "File-backed cache estimate   \(memoryLabel(snapshot.fileBacked))",
        "Anonymous RAM   \(memoryLabel(snapshot.anonymous))",
        "Wired RAM   \(memoryLabel(snapshot.wired))",
        "Compressed RAM   \(memoryLabel(snapshot.compressed))",
        "Swap on disk   \(snapshot.swapUsed.map(memoryLabel) ?? "Unavailable")",
        "Memory pressure   \(snapshot.pressure ?? "Unavailable")"
    ]
}

@_silgen_name("ramwatch_smc_open")
private func openSMC() -> UInt32

@_silgen_name("ramwatch_smc_close")
private func closeSMC(_ connection: UInt32)

@_silgen_name("ramwatch_smc_read")
private func readSMC(_ connection: UInt32, _ key: UnsafePointer<CChar>) -> Double

private final class ThermalMonitor {
    private lazy var hid = TemperatureReader()
    private lazy var smc = openSMC()
    private var smcOpened = false
    private var hottestSinceLaunch: Double?

    deinit {
        if smcOpened && smc != 0 { closeSMC(smc) }
    }

    func read() -> (summary: [String], details: [String], cpuTemperature: Double?) {
        let thermalState: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalState = "Nominal"
        case .fair: thermalState = "Fair"
        case .serious: thermalState = "Serious"
        case .critical: thermalState = "Critical"
        @unknown default: thermalState = "Unavailable"
        }
        var summary = ["macOS thermal state   \(thermalState)"]
        var details = [String]()
        let hidReadings = hid?.read() ?? []
        for (label, prefix) in [("Battery", "gas gauge battery"), ("SSD NAND", "NAND"), ("PMU die", "PMU tdie")] {
            if let maxValue = hidReadings.filter({ $0.name.hasPrefix(prefix) }).map(\.celsius).max() {
                summary.append("\(label)   \(temperatureLabel(maxValue))")
            }
        }

        smcOpened = true
        var siliconTemperatures = [Double]()
        // Sensor keys vary across Apple silicon generations. Only use the
        // labeled SMC map on the hardware family it describes.
        var brand = [CChar](repeating: 0, count: 128)
        var brandLength = brand.count
        let brandResult = brand.withUnsafeMutableBytes {
            sysctlbyname("machdep.cpu.brand_string", $0.baseAddress, &brandLength, nil, 0)
        }
        let brandName = brandResult == 0 ? String(cString: brand) : ""
        let hasKnownSMCZones = brandName.hasPrefix("Apple M1 Pro") || brandName.hasPrefix("Apple M1 Max")
        let zones: [(String, [String])] = hasKnownSMCZones ? [
            ("CPU", [
                "Te01", "Te02", "Tp01", "Tp02", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0I", "Tp0L",
                "Tp0M", "Tp0P", "Tp0Q", "Tp0T", "Tp0U", "Tp0X", "Tp0Y", "Tp0b"
            ]),
            ("GPU", ["Tg05", "Tg0D", "Tg0L", "Tg0T"]),
            ("Memory", ["Tm02", "Tm06", "Tm08", "Tm09"])
        ] : []
        var cpuTemperature: Double?
        for (label, keys) in zones {
            let readings = keys.compactMap { key -> (String, Double)? in
                let value = key.withCString { readSMC(smc, $0) }
                guard (10...125).contains(value) else { return nil }
                return (key, value)
            }
            guard let maxValue = readings.map({ $0.1 }).max() else { continue }
            summary.append("\(label) hottest zone   \(temperatureLabel(maxValue))")
            if label == "CPU" { cpuTemperature = maxValue }
            siliconTemperatures.append(maxValue)
            details += readings.map { "\(label) · \($0.0)   \(temperatureLabel($0.1))" }
        }

        for index in 0..<2 {
            let speed = "F\(index)Ac".withCString { readSMC(smc, $0) }
            if (0...15000).contains(speed) {
                summary.append(String(format: "Fan %d   %.0f rpm", index + 1, speed))
            }
        }

        let temperatures = siliconTemperatures + hidReadings.filter { !$0.name.hasSuffix("tcal") }.map(\.celsius)
        if let hottest = temperatures.max() {
            hottestSinceLaunch = max(hottestSinceLaunch ?? hottest, hottest)
            summary.append("Hottest sampled since launch   \(temperatureLabel(hottestSinceLaunch ?? hottest))")
        }
        let groups = Dictionary(grouping: hidReadings, by: \.name)
        for name in groups.keys.sorted() {
            guard let readings = groups[name], let low = readings.map(\.celsius).min(),
                  let high = readings.map(\.celsius).max() else { continue }
            let lowLabel = temperatureLabel(low)
            let highLabel = temperatureLabel(high)
            let range = lowLabel == highLabel ? lowLabel : "\(lowLabel)–\(highLabel)"
            details.append("\(name)   \(range)")
        }
        if details.isEmpty { details.append("Hardware temperature sensors unavailable") }
        return (summary, details, cpuTemperature)
    }

    private func temperatureLabel(_ value: Double) -> String {
        String(format: "%.1f °C", value)
    }
}

private func detailedMemoryRows(_ snapshot: MemorySnapshot) -> [String] {
    let savings = snapshot.uncompressedEquivalent - min(snapshot.compressed, snapshot.uncompressedEquivalent)
    return [
        "Active pages   \(memoryLabel(snapshot.active))",
        "Inactive pages   \(memoryLabel(snapshot.inactive))",
        "Speculative cache   \(memoryLabel(snapshot.speculative))",
        "Purgeable pages   \(memoryLabel(snapshot.purgeable))",
        "Uncompressed equivalent   \(memoryLabel(snapshot.uncompressedEquivalent))",
        "Estimated RAM saved by compression   \(memoryLabel(savings))",
        "Current swap capacity   \(snapshot.swapCapacity.map(memoryLabel) ?? "Unavailable")",
        "Swap in since boot   \(memoryLabel(snapshot.swapReads))",
        "Swap out since boot   \(memoryLabel(snapshot.swapWrites))"
    ]
}

private struct MemoryTrend {
    private var samples: [(time: TimeInterval, value: MemorySnapshot)] = []

    mutating func record(_ snapshot: MemorySnapshot) {
        let now = ProcessInfo.processInfo.systemUptime
        samples.append((now, snapshot))
        samples.removeAll { now - $0.time > 30 * 60 }
    }

    func rows() -> [String] {
        guard let latest = samples.last, let oldest = samples.first else { return [] }
        var rows = [String]()
        if let baseline = samples.last(where: { latest.time - $0.time >= 10 }) {
            let seconds = latest.time - baseline.time
            let recentIn = latest.value.swapReads - min(latest.value.swapReads, baseline.value.swapReads)
            let recentOut = latest.value.swapWrites - min(latest.value.swapWrites, baseline.value.swapWrites)
            rows.append(String(format: "Swap rate · in %.2f / out %.2f MiB/s", Double(recentIn) / seconds / mebibyte, Double(recentOut) / seconds / mebibyte))
        }
        if latest.time - oldest.time >= 10 {
            let elapsed = Int(latest.time - oldest.time)
            let window = elapsed < 60 ? "\(elapsed) sec" : "\(elapsed / 60) min"
            let low = samples.map { $0.value.available }.min() ?? latest.value.available
            rows.append("Lowest available · past \(window)   \(memoryLabel(low))")
            if let peak = samples.compactMap({ $0.value.swapUsed }).max() {
                rows.append("Peak swap · past \(window)   \(memoryLabel(peak))")
            }
        }
        return rows
    }
}

private struct HistoryLog {
    static let preference = "SaveMetricsHistory"
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/RAM Watch", isDirectory: true)

    let directory: URL

    func append(_ sample: AppSample, memory: MemorySnapshot?, cpuTemperature: Double?, at date: Date = .now) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let formatter = ISO8601DateFormatter()
        let timestamp = formatter.string(from: date)
        let cutoff = String(formatter.string(from: date.addingTimeInterval(-6 * 86_400)).prefix(10))
        let file = directory.appendingPathComponent("history-\(timestamp.prefix(10)).jsonl")
        for old in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let name = old.lastPathComponent
            guard name.range(of: #"^history-\d{4}-\d{2}-\d{2}\.jsonl$"#, options: .regularExpression) != nil else { continue }
            if String(name.dropFirst(8).prefix(10)) < cutoff { try fm.removeItem(at: old) }
        }
        let highestCPU = sample.apps.sorted { (sample.cpuByApp[$0.id] ?? -1) > (sample.cpuByApp[$1.id] ?? -1) }
        var seen = Set<String>()
        let apps = (Array(sample.apps.prefix(16)) + Array(highestCPU.prefix(16))).compactMap { app -> [String: Any]? in
            guard seen.insert(app.id).inserted else { return nil }
            var row: [String: Any] = ["name": app.name, "footprint_bytes": app.footprint]
            row["compressed_bytes"] = sample.byApp[app.id]
            row["cpu_percent"] = sample.cpuByApp[app.id].map { ($0 * 10).rounded() / 10 }
            return row
        }
        var row: [String: Any] = ["time": timestamp, "apps": apps]
        row["available_bytes"] = memory?.available
        row["compressed_bytes"] = memory?.compressed
        row["swap_bytes"] = memory?.swapUsed
        row["memory_pressure"] = memory?.pressure
        row["cpu_temperature_c"] = cpuTemperature
        var line = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        line.append(0x0a)
        if !fm.fileExists(atPath: file.path) {
            try line.write(to: file, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } else {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        }
    }
}

private final class RAMWatch: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var timer: Timer?
    private var memoryTrend = MemoryTrend()
    private let thermal = ThermalMonitor()
    private var thermalSummary: [String] = []
    private var thermalDetails: [String] = []
    private var cpuTemperature: Double?
    private var lastThermalSample: TimeInterval = -.infinity
    private var lastAppSampleAttempt: TimeInterval = -.infinity
    private var appSampleInProgress = false
    private var appSample: AppSample?
    private var compressionHistory = CompressionHistory()
    private var historyWriteFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        status.menu = menu
        refreshTitle()
        let timer = Timer(timeInterval: 12, repeats: true) { [weak self] _ in
            self?.refreshTitle()
        }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refreshTitle() {
        let snapshot = MemorySnapshot.read()
        if let snapshot { memoryTrend.record(snapshot) }
        let available = snapshot.map { memoryLabel($0.available) } ?? "—"
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastThermalSample >= 15 {
            let temperatures = thermal.read()
            thermalSummary = temperatures.summary
            thermalDetails = temperatures.details
            cpuTemperature = temperatures.cpuTemperature
            lastThermalSample = now
        }
        refreshAppsIfDue()
        let temperature = cpuTemperature.map { String(format: "  %.0f °C", $0) } ?? ""
        status.button?.title = "RAM \(available)\(temperature)"
        status.button?.toolTip = (["Estimated available RAM: \(available)"] + thermalSummary).joined(separator: "\n")
        status.button?.setAccessibilityLabel("RAM Watch. Estimated available memory: \(available)")
    }

    private func refreshAppsIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        let previous = appSample
        let cadence: TimeInterval = previous?.cpuByApp.isEmpty == true ? 12 : 60
        guard !appSampleInProgress, now - lastAppSampleAttempt >= cadence else { return }
        lastAppSampleAttempt = now
        appSampleInProgress = true
        let save = UserDefaults.standard.bool(forKey: HistoryLog.preference)
        let temperature = cpuTemperature
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let sample = AppSample.read(previous: previous)
            var writeFailed = false
            if save {
                do {
                    try HistoryLog(directory: HistoryLog.directory).append(sample, memory: MemorySnapshot.read(),
                                                                          cpuTemperature: temperature)
                } catch {
                    writeFailed = true
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.appSample = sample
                self.compressionHistory.record(sample)
                self.appSampleInProgress = false
                self.historyWriteFailed = writeFailed
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshTitle()
        menu.removeAllItems()
        if let snapshot = MemorySnapshot.read() {
            memoryRows(snapshot).forEach { menu.addItem(withTitle: $0, action: nil, keyEquivalent: "") }
            addDetails("Memory details and recent activity", rows: detailedMemoryRows(snapshot) + memoryTrend.rows())
        } else {
            menu.addItem(withTitle: "Memory statistics unavailable", action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        thermalSummary.forEach { menu.addItem(withTitle: $0, action: nil, keyEquivalent: "") }
        addDetails("Individual temperature sensors", rows: thermalDetails)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Memory and CPU by app", action: nil, keyEquivalent: "")
        let sample = appSample
        let apps = sample?.apps ?? AppMemory.group(ProcessMemory.readAll())
        let processes = apps.flatMap(\.processes).sorted { $0.footprint > $1.footprint }
        if let sample, !sample.byPID.isEmpty {
            let age = Int(ProcessInfo.processInfo.systemUptime - sample.time)
            menu.addItem(withTitle: "Sampled \(age)s ago · compressed counts are separate from disk swap", action: nil, keyEquivalent: "")
        } else if appSampleInProgress {
            menu.addItem(withTitle: "Collecting app memory and CPU…", action: nil, keyEquivalent: "")
        }
        if apps.isEmpty {
            menu.addItem(withTitle: "Process details unavailable", action: nil, keyEquivalent: "")
        }
        for app in apps.prefix(6) {
            let item = menu.addItem(withTitle: appLabel(app, sample: sample, history: compressionHistory),
                                    action: nil, keyEquivalent: "")
            item.submenu = processMenu(app, sample: sample)
        }
        if let sample {
            let busiest = apps.filter { (sample.cpuByApp[$0.id] ?? 0) >= 0.1 }
                .sorted { (sample.cpuByApp[$0.id] ?? 0) > (sample.cpuByApp[$1.id] ?? 0) }
            addDetails("Highest CPU use · 100% is one core", rows: busiest.prefix(8).map {
                appLabel($0, sample: sample, history: compressionHistory)
            })
            let growing = apps.compactMap { app -> (AppMemory, Int64)? in
                guard let trend = compressionHistory.trend(for: app, sample: sample),
                      trend.difference >= 1 << 20 else { return nil }
                return (app, trend.difference)
            }.sorted { $0.1 > $1.1 }
            addDetails("Biggest recent increases in compression", rows: growing.prefix(8).map {
                appLabel($0.0, sample: sample, history: compressionHistory)
            })
        }
        if apps.count > 6 {
            let moreApps = NSMenu(title: "More apps")
            for start in stride(from: 6, to: apps.count, by: 24) {
                let end = min(start + 24, apps.count)
                let title = "Apps \(start + 1)–\(end) by footprint"
                let page = NSMenu(title: title)
                for app in apps[start..<end] {
                    let item = page.addItem(withTitle: appLabel(app, sample: sample, history: compressionHistory),
                                            action: nil, keyEquivalent: "")
                    item.submenu = processMenu(app, sample: sample)
                }
                moreApps.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = page
            }
            menu.addItem(withTitle: "More apps", action: nil, keyEquivalent: "").submenu = moreApps
        }
        addDetails("Top individual processes", rows: processes.prefix(20).map(\.detail))
        menu.addItem(.separator())
        let saving = UserDefaults.standard.bool(forKey: HistoryLog.preference)
        let logging = menu.addItem(withTitle: "Save local metrics history", action: #selector(toggleHistory), keyEquivalent: "")
        logging.target = self
        logging.state = saving ? .on : .off
        if historyWriteFailed && saving {
            menu.addItem(withTitle: "Unable to save metrics history", action: nil, keyEquivalent: "")
        }
        if FileManager.default.fileExists(atPath: HistoryLog.directory.path) {
            menu.addItem(withTitle: "Open Metrics Log Folder", action: #selector(openHistory), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Open Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit RAM Watch", action: #selector(quit), keyEquivalent: "q").target = self
    }

    private func processMenu(_ app: AppMemory, sample: AppSample?) -> NSMenu {
        let submenu = NSMenu(title: app.name)
        if sample?.byApp[app.id] != nil, let peak = compressionHistory.peak(for: app) {
            submenu.addItem(withTitle: "Peak compression · up to 30 min   \(memoryLabel(peak))",
                            action: nil, keyEquivalent: "")
            submenu.addItem(.separator())
        }
        for process in app.processes {
            let compressed = sample?.byPID[process.pid].map(memoryLabel) ?? "Unavailable"
            submenu.addItem(withTitle: "\(process.detail) · \(compressed) compressed", action: nil, keyEquivalent: "")
        }
        return submenu
    }

    private func addDetails(_ title: String, rows: [String]) {
        guard !rows.isEmpty else { return }
        let submenu = NSMenu(title: title)
        rows.forEach { submenu.addItem(withTitle: $0, action: nil, keyEquivalent: "") }
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
    }

    @objc private func toggleHistory() {
        let defaults = UserDefaults.standard
        let enabled = !defaults.bool(forKey: HistoryLog.preference)
        defaults.set(enabled, forKey: HistoryLog.preference)
        if enabled {
            lastAppSampleAttempt = -.infinity
            refreshAppsIfDue()
        }
    }

    @objc private func openHistory() {
        NSWorkspace.shared.open(HistoryLog.directory)
    }

    @objc private func openActivityMonitor() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

if CommandLine.arguments.contains("--snapshot") {
    guard let snapshot = MemorySnapshot.read() else { exit(1) }
    (memoryRows(snapshot) + detailedMemoryRows(snapshot)).forEach { print($0) }
    let thermal = ThermalMonitor().read()
    (thermal.summary + thermal.details).forEach { print($0) }
    AppMemory.group(ProcessMemory.readAll()).prefix(12).forEach { print($0.label) }
} else if CommandLine.arguments.contains("--compression-snapshot") || CommandLine.arguments.contains("--cpu-snapshot") {
    let cpuSnapshot = CommandLine.arguments.contains("--cpu-snapshot")
    let first = AppSample.read()
    if cpuSnapshot { Thread.sleep(forTimeInterval: 1) }
    let sample = cpuSnapshot ? AppSample.read(previous: first) : first
    guard cpuSnapshot ? !sample.cpuByApp.isEmpty : !sample.byApp.isEmpty else { exit(1) }
    let apps = cpuSnapshot
        ? sample.apps.sorted { (sample.cpuByApp[$0.id] ?? -1) > (sample.cpuByApp[$1.id] ?? -1) }
        : sample.apps
    var history = CompressionHistory()
    history.record(sample)
    for app in apps.prefix(20) {
        print(appLabel(app, sample: sample, history: history))
    }
} else if CommandLine.arguments.contains("--apps") {
    for app in AppMemory.group(ProcessMemory.readAll()) {
        print(app.label)
        for process in app.processes { print("  \(process.detail)") }
    }
} else {
    let app = NSApplication.shared
    let delegate = RAMWatch()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
