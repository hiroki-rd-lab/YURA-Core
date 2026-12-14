import CoreGraphics
import Darwin
import Foundation
import IOKit.ps

enum ResearchMode: String, Codable, CaseIterable, Sendable { case manual, assisted, autonomous, paused }
enum ResearchTrigger: String, Codable, CaseIterable, Sendable { case manual, time, interval, afterCompletion, idle }

struct ResearchSettingRange: Encodable {
    let min: Int
    let max: Int

    init(_ min: Int, _ max: Int) { self.min = min; self.max = max }

    func clamp(_ value: Int) -> Int { Swift.max(min, Swift.min(max, value)) }
}

struct ResearchActivityPreset: Encodable {
    let id: String
    let minutesLimit: Int
    let modelCallsLimit: Int
    let dailyLimit: Int

    static let available = [
        Self(id: "light", minutesLimit: 15, modelCallsLimit: 12, dailyLimit: 2),
        Self(id: "standard", minutesLimit: 60, modelCallsLimit: 60, dailyLimit: 5),
        Self(id: "intensive", minutesLimit: 180, modelCallsLimit: 200, dailyLimit: 10),
        Self(id: "extended", minutesLimit: 720, modelCallsLimit: 500, dailyLimit: 20)
    ]
}

struct ResearchSettings: Codable, Equatable, Sendable {
    var mode: ResearchMode = .manual
    var trigger: ResearchTrigger = .manual
    var startHour = 10
    var endHour = 19
    var timeHour = 14
    var timeMinute = 0
    var intervalMinutes = 180
    var idleMinutes = 20
    var dailyLimit = 1
    var minutesLimit = 5
    var modelCallsLimit = 2
    var networkCallsLimit = 0
    var storageMB = 64
    var allowBattery = false
    var modelPolicy = "light"
    var localModel: String? = nil
    var codexModel: String? = nil
    var notifications = "pet"
    var studioEnabled: Bool? = nil
    var scientificEnabled: Bool? = nil
    var scientificAwaitLiterature: Bool? = nil
    var collectiveEnabled: Bool? = nil

    private static var rangeRules: [(String, WritableKeyPath<Self, Int>, ResearchSettingRange)] { [
        ("startHour", \.startHour, .init(0, 23)),
        ("endHour", \.endHour, .init(0, 24)),
        ("timeHour", \.timeHour, .init(0, 23)),
        ("timeMinute", \.timeMinute, .init(0, 59)),
        ("intervalMinutes", \.intervalMinutes, .init(1, 1_440)),
        ("idleMinutes", \.idleMinutes, .init(5, 180)),
        ("dailyLimit", \.dailyLimit, .init(1, 100)),
        ("minutesLimit", \.minutesLimit, .init(1, 1_440)),
        ("modelCallsLimit", \.modelCallsLimit, .init(0, 1_000)),
        ("networkCallsLimit", \.networkCallsLimit, .init(0, 100)),
        ("storageMB", \.storageMB, .init(4, 102_400))
    ] }

    static var limits: [String: ResearchSettingRange] {
        Dictionary(uniqueKeysWithValues: rangeRules.map { ($0.0, $0.2) })
    }

    mutating func normalize() {
        for (_, key, range) in Self.rangeRules { self[keyPath: key] = range.clamp(self[keyPath: key]) }
        if !["light", "quality", "selected", "opencode", "local", "codex", "adaptive"].contains(modelPolicy) {
            modelPolicy = "light"
        }
        localModel = Self.modelIdentifier(localModel)
        codexModel = Self.modelIdentifier(codexModel)
        if !["pet", "quiet", "daily", "off"].contains(notifications) { notifications = "pet" }
    }

    private static func modelIdentifier(_ id: String?) -> String? {
        guard let id, (1...200).contains(id.utf8.count),
              id.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return id
    }

    var byteLimit: Int { storageMB * 1_024 * 1_024 }
}

struct ResearchUsage: Codable, Equatable, Sendable {
    var day = Calendar.current.startOfDay(for: Date())
    var runs = 0
    var modelCalls = 0
    var networkCalls = 0
    var bytes = 0

    mutating func rollDay(_ now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        guard today > day else { return }
        self = .init(day: today, bytes: bytes)
    }
}

struct ResearchResources: Codable, Equatable, Sendable {
    var cpuPercent: Int?
    var memoryPressure: String
    var swapMB: Int?
    var thermal: String
    var diskFreeMB: Int?
    var idleSeconds: Int
    var battery: Bool?
    var lowPower: Bool
    var gpuPercent: Int? = nil
    var memoryUsedMB: Int? = nil
    var processMemoryMB: Int? = nil
    var processCPUPercent: Int? = nil
    var batteryPercent: Int? = nil

    static let minimumDiskMB = 8 * 1_024

    func blocker(_ settings: ResearchSettings, running: Bool, enforcePower: Bool) -> String? {
        if enforcePower, !settings.allowBattery, battery != false { return "電源接続を待っています。" }
        if enforcePower, battery == true, let batteryPercent, batteryPercent < 20 {
            return "バッテリー残量が20%を下回っています。"
        }
        if enforcePower && lowPower { return "低電力モードが解除されるまで待機します。" }
        if ["serious", "critical"].contains(thermal) { return "Macの温度状態が改善するまで待機します。" }
        if ["warning", "critical"].contains(memoryPressure) { return "メモリプレッシャーが下がるまで待機します。" }
        if let cpuPercent, cpuPercent >= (running ? 86 : 68) { return "CPUの負荷が下がるまで待機します。" }
        if let diskFreeMB, diskFreeMB < Self.minimumDiskMB { return "Mac用の空き容量8 GiBを確保するため待機しています。" }
        if enforcePower, memoryPressure == "unknown" || diskFreeMB == nil { return "Macの負荷または空き容量を確認しています。" }
        return nil
    }
}

struct ResearchRunMetrics: Codable, Equatable, Sendable {
    var elapsedSeconds = 0
    var samples = 0
    var cpuPeakPercent: Int?
    var memoryPeakMB: Int?
    var processMemoryPeakMB: Int?
    var swapPeakMB: Int?
    var modelCalls = 0
    var modelSeconds: Double = 0

    mutating func observe(_ resource: ResearchResources) {
        samples += 1
        cpuPeakPercent = Self.peak(cpuPeakPercent, resource.cpuPercent)
        memoryPeakMB = Self.peak(memoryPeakMB, resource.memoryUsedMB)
        processMemoryPeakMB = Self.peak(processMemoryPeakMB, resource.processMemoryMB)
        swapPeakMB = Self.peak(swapPeakMB, resource.swapMB)
    }

    private static func peak(_ previous: Int?, _ sample: Int?) -> Int? {
        guard let sample else { return previous }
        return max(previous ?? sample, sample)
    }
}

struct ResearchScheduleStatus: Equatable, Encodable {
    enum Status: String, Encodable { case inactive, scheduled, waiting, ready, running }

    let status: Status
    let reason: String
    var nextAt: Date? = nil
}

enum ResearchSchedule {
    private static let timeWindow: TimeInterval = 15 * 60

    static func due(_ settings: ResearchSettings, now: Date, usage: ResearchUsage, lastLaunch: Date?,
                    lastCompletion: Date?, idleSeconds: Int, calendar: Calendar = .current) -> Bool {
        guard settings.mode == .autonomous, settings.trigger != .manual, usage.runs < settings.dailyLimit,
              usage.bytes < settings.byteLimit, insideHours(settings, now, calendar: calendar) else { return false }
        let interval = TimeInterval(settings.intervalMinutes * 60)
        let sinceLaunch = lastLaunch.map { now.timeIntervalSince($0) } ?? .infinity
        switch settings.trigger {
        case .manual: return false
        case .time:
            guard let date = calendar.date(bySettingHour: settings.timeHour, minute: settings.timeMinute, second: 0, of: now),
                  (0..<timeWindow).contains(now.timeIntervalSince(date)) else { return false }
            return lastLaunch.map { !calendar.isDate($0, inSameDayAs: now) } ?? true
        case .interval: return sinceLaunch >= interval
        case .afterCompletion:
            if let lastLaunch {
                guard let lastCompletion, lastCompletion >= lastLaunch else { return false }
                return now.timeIntervalSince(lastCompletion) >= interval
            }
            return true
        case .idle: return idleSeconds >= settings.idleMinutes * 60 && sinceLaunch >= interval
        }
    }

    static func forecast(_ settings: ResearchSettings, now: Date, earliest: Date, usage: ResearchUsage,
                         lastLaunch: Date?, lastCompletion: Date?, idleSeconds: Int,
                         resuming: Bool, calendar: Calendar = .current) -> ResearchScheduleStatus {
        guard settings.trigger != .manual else {
            return .init(status: .inactive, reason: "開始条件が手動です。「研究を始める」から開始できます。")
        }
        var usage = usage
        usage.rollDay(now, calendar: calendar)
        if resuming {
            let needsModelReset = usage.modelCalls >= settings.modelCallsLimit && settings.modelCallsLimit > 0
            let boundary = needsModelReset ? calendar.date(byAdding: .day, value: 1, to: usage.day) : nil
            let time = nextActiveTime(settings, from: max(now, earliest, boundary ?? now), calendar: calendar)
            if time == now { return .init(status: .ready, reason: "次の確認で保留中の研究を再開します。") }
            let reason = needsModelReset ? "モデル呼び出しの上限がリセットされた後に継続します。" : "保留中の研究を再開できる最も早い時刻です。"
            return .init(status: .scheduled, reason: reason, nextAt: time)
        }
        if now >= earliest, due(settings, now: now, usage: usage, lastLaunch: lastLaunch,
                                lastCompletion: lastCompletion, idleSeconds: idleSeconds, calendar: calendar) {
            return .init(status: .ready, reason: "開始条件を満たしました。次の確認で開始します。")
        }

        let usedDailyLimit = usage.runs >= settings.dailyLimit
        let budgetBoundary = usedDailyLimit ? calendar.date(byAdding: .day, value: 1, to: usage.day) : nil
        let dailyMessage = usedDailyLimit ? "本日の研究件数が上限に達しました。" : ""
        let first = max(now, earliest, budgetBoundary ?? now)
        let interval = TimeInterval(settings.intervalMinutes * 60)
        let next: Date?
        switch settings.trigger {
        case .manual:
            next = nil
        case .time:
            next = nextTimedStart(settings, from: first, lastLaunch: lastLaunch, calendar: calendar)
            if next == nil {
                return .init(status: .waiting, reason: "指定時刻と活動可能時間帯が重なっていません。設定を確認してください。")
            }
        case .interval, .idle:
            if settings.trigger == .idle, idleSeconds < settings.idleMinutes * 60 {
                return .init(status: .waiting, reason: dailyMessage + "Macが\(settings.idleMinutes)分間アイドルになると開始できます。")
            }
            let intervalBoundary = lastLaunch?.addingTimeInterval(interval) ?? first
            next = nextActiveTime(settings, from: max(first, intervalBoundary), calendar: calendar)
        case .afterCompletion:
            if let lastLaunch {
                guard let lastCompletion, lastCompletion >= lastLaunch else {
                    return .init(status: .waiting, reason: dailyMessage + "直前の研究が完了すると次の開始時刻が決まります。")
                }
                next = nextActiveTime(settings, from: max(first, lastCompletion.addingTimeInterval(interval)), calendar: calendar)
            } else {
                next = nextActiveTime(settings, from: first, calendar: calendar)
            }
        }

        guard let next else { return .init(status: .waiting, reason: dailyMessage + "開始可能な時刻を確認できません。") }
        let message: String
        if usedDailyLimit { message = dailyMessage + "上限がリセットされた後の目安です。" }
        else if !insideHours(settings, now, calendar: calendar) { message = "活動可能時間帯を待っています。" }
        else if settings.trigger == .idle { message = "Macがアイドルのままなら開始できる最も早い時刻です。" }
        else { message = "設定した開始条件を満たす最も早い時刻です。" }
        return .init(status: .scheduled, reason: message, nextAt: next)
    }

    private static func insideHours(_ settings: ResearchSettings, _ date: Date, calendar: Calendar) -> Bool {
        let hour = calendar.component(.hour, from: date)
        if settings.startHour == settings.endHour { return true }
        if settings.startHour < settings.endHour {
            return settings.startHour <= hour && hour < settings.endHour
        }
        return hour >= settings.startHour || hour < settings.endHour
    }

    static func activeWindowRemaining(_ settings: ResearchSettings, now: Date,
                                      calendar: Calendar = .current) -> Int? {
        guard settings.startHour != settings.endHour,
              !(settings.startHour == 0 && settings.endHour == 24) else { return nil }
        guard insideHours(settings, now, calendar: calendar) else { return 0 }
        return calendar.nextDate(after: now, matching: .init(hour: settings.endHour % 24, minute: 0, second: 0),
                                 matchingPolicy: .nextTime).map { max(0, Int($0.timeIntervalSince(now))) }
    }

    private static func nextActiveTime(_ settings: ResearchSettings, from date: Date, calendar: Calendar) -> Date? {
        if insideHours(settings, date, calendar: calendar) { return date }
        return calendar.nextDate(after: date, matching: .init(hour: settings.startHour, minute: 0, second: 0),
                                 matchingPolicy: .nextTime).flatMap {
            insideHours(settings, $0, calendar: calendar) ? $0 : nil
        }
    }

    private static func nextTimedStart(_ settings: ResearchSettings, from first: Date,
                                       lastLaunch: Date?, calendar: Calendar) -> Date? {
        let startOfFirstDay = calendar.startOfDay(for: first)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfFirstDay),
                  let endOfDay = calendar.date(byAdding: .day, value: 1, to: day),
                  let time = calendar.date(bySettingHour: settings.timeHour, minute: settings.timeMinute, second: 0, of: day),
                  !calendar.isDate(lastLaunch ?? .distantPast, inSameDayAs: day),
                  let opening = nextActiveTime(settings, from: max(first, time), calendar: calendar),
                  opening < min(time.addingTimeInterval(timeWindow), endOfDay) else { continue }
            return opening
        }
        return nil
    }
}

@MainActor
final class ResearchResourceMonitor {
    private let disk: URL
    private var previousCPU: (busy: UInt64, total: UInt64)?
    private var previousProcessCPU: (used: TimeInterval, uptime: TimeInterval)?
    private var pressure: DispatchSourceMemoryPressure?
    private var observedPressure = "unknown"

    init(disk: URL) {
        self.disk = disk
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let state = self.pressure?.data else { return }
                self.observedPressure = state.contains(.critical) ? "critical" : state.contains(.warning) ? "warning" : "normal"
            }
        }
        pressure = source
        source.resume()
    }

    func stop() { pressure?.cancel(); pressure = nil }

    func sample() -> ResearchResources {
        let info = ProcessInfo.processInfo
        let thermal: String
        switch info.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        let bytes = (try? FileManager.default.attributesOfFileSystem(forPath: disk.path)[.systemFreeSize] as? NSNumber)?.int64Value
        let inputEvents: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        let idle = inputEvents
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .filter { $0.isFinite && $0 >= 0 }.min() ?? 0
        let (power, batteryPercent) = battery()
        let process = sampleProcess(info.systemUptime)
        return .init(cpuPercent: sampleCPU(), memoryPressure: measuredPressure(), swapMB: sampleSwap(),
                     thermal: thermal, diskFreeMB: bytes.map { Int($0 / 1_048_576) },
                     idleSeconds: idle.isFinite ? Int(max(0, min(idle, 86_400))) : 0,
                     battery: power, lowPower: info.isLowPowerModeEnabled, memoryUsedMB: sampleMemory(),
                     processMemoryMB: process.memory, processCPUPercent: process.cpu, batteryPercent: batteryPercent)
    }

    private func battery() -> (usingBattery: Bool?, percent: Int?) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (nil, nil) }
        let power = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return (power.map { $0 == kIOPSBatteryPowerValue }, min(100, max(0, current * 100 / maximum)))
        }
        return (power.map { $0 == kIOPSBatteryPowerValue }, nil)
    }

    private func sampleProcess(_ uptime: TimeInterval) -> (memory: Int?, cpu: Int?) {
        var usage = proc_taskinfo()
        let bytes = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &usage, bytes) == bytes else { return (nil, nil) }
        let memory = Int(usage.pti_resident_size / 1_048_576)
        let used = (Double(usage.pti_total_user) + Double(usage.pti_total_system)) / 1_000_000_000
        defer { previousProcessCPU = (used, uptime) }
        guard let previousProcessCPU, uptime > previousProcessCPU.uptime, used >= previousProcessCPU.used else {
            return (memory, nil)
        }
        return (memory, Int((used - previousProcessCPU.used) * 100 / (uptime - previousProcessCPU.uptime)))
    }

    private func sampleMemory() -> Int? {
        var data = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &data) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let usedPages = UInt64(data.active_count) + UInt64(data.wire_count) + UInt64(data.compressor_page_count)
        return Int(usedPages * UInt64(getpagesize()) / 1_048_576)
    }

    private func measuredPressure() -> String {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return observedPressure }
        switch value {
        case 1: return "normal"
        case 2: return "warning"
        case 4: return "critical"
        default: return observedPressure
        }
    }

    private func sampleSwap() -> Int? {
        var data = [UInt64](repeating: 0, count: 4)
        var size = data.count * MemoryLayout<UInt64>.size
        let result = data.withUnsafeMutableBytes { sysctlbyname("vm.swapusage", $0.baseAddress, &size, nil, 0) }
        guard result == 0, size >= 24 else { return nil }
        return Int(data[2] / 1_048_576)
    }

    private func sampleCPU() -> Int? {
        var data = host_cpu_load_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &data) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        let busy = UInt64(data.cpu_ticks.0) + UInt64(data.cpu_ticks.1) + UInt64(data.cpu_ticks.3)
        let total = busy + UInt64(data.cpu_ticks.2)
        defer { previousCPU = (busy, total) }
        guard let previousCPU, total > previousCPU.total, busy >= previousCPU.busy else { return nil }
        return min(100, Int((busy - previousCPU.busy) * 100 / (total - previousCPU.total)))
    }
}
