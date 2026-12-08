// HardwareMetrics.swift
// Absorbed Apple Silicon sampling paths (power / bandwidth / live CPU+GPU clocks /
// curated sensors / bottleneck). Delta-based (no Thread.sleep); MIT-adapted from
// SiliconScope (Calida Lab) + exelban/stats sensor keys.
// ponytail: one file for all new IOReport rails; SystemMonitor wires UI state.

import Foundation
import IOKit

// MARK: - IOReport (private, dlopen)

enum IOReportRuntime {
    typealias CopyAllChannelsFn = @convention(c) (UInt64, UInt64) -> Unmanaged<CFDictionary>?
    typealias CopyChannelsInGroupFn = @convention(c) (
        CFString?, CFString?, UInt64, UInt64, UInt64
    ) -> Unmanaged<CFDictionary>?
    typealias CreateSubscriptionFn = @convention(c) (
        UnsafeRawPointer?,
        CFMutableDictionary,
        UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?,
        UInt64,
        UnsafeRawPointer?
    ) -> UnsafeRawPointer?
    typealias CreateSamplesFn = @convention(c) (UnsafeRawPointer, CFMutableDictionary, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDeltaFn = @convention(c) (CFDictionary, CFDictionary, UnsafeRawPointer?) -> Unmanaged<CFDictionary>?
    typealias ChannelStringFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias SimpleIntegerFn = @convention(c) (CFDictionary, Int32) -> Int64
    typealias MergeChannelsFn = @convention(c) (CFMutableDictionary, CFMutableDictionary, UnsafeRawPointer?) -> Void
    typealias ChannelFormatFn = @convention(c) (CFDictionary) -> Int32

    private struct LibraryHandle: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer?
    }

    private static let libraryHandle = LibraryHandle(
        raw: dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL)
    )

    private static func load<T>(_ symbol: String, as type: T.Type) -> T? {
        guard let raw = dlsym(libraryHandle.raw, symbol) else { return nil }
        return unsafeBitCast(raw, to: type)
    }

    static let copyAllChannels = load("IOReportCopyAllChannels", as: CopyAllChannelsFn.self)
    static let copyChannelsInGroup = load("IOReportCopyChannelsInGroup", as: CopyChannelsInGroupFn.self)
    static let createSubscription = load("IOReportCreateSubscription", as: CreateSubscriptionFn.self)
    static let createSamples = load("IOReportCreateSamples", as: CreateSamplesFn.self)
    static let createSamplesDelta = load("IOReportCreateSamplesDelta", as: CreateSamplesDeltaFn.self)
    static let channelGetGroup = load("IOReportChannelGetGroup", as: ChannelStringFn.self)
    static let channelGetSubGroup = load("IOReportChannelGetSubGroup", as: ChannelStringFn.self)
    static let channelGetChannelName = load("IOReportChannelGetChannelName", as: ChannelStringFn.self)
    static let channelGetUnitLabel = load("IOReportChannelGetUnitLabel", as: ChannelStringFn.self)
    static let simpleGetIntegerValue = load("IOReportSimpleGetIntegerValue", as: SimpleIntegerFn.self)
    static let stateGetCount = load("IOReportStateGetCount", as: (@convention(c) (CFDictionary) -> Int32).self)
    static let stateGetNameForIndex = load("IOReportStateGetNameForIndex", as: (@convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?).self)
    static let stateGetResidency = load("IOReportStateGetResidency", as: (@convention(c) (CFDictionary, Int32) -> Int64).self)
    static let mergeChannels = load("IOReportMergeChannels", as: MergeChannelsFn.self)
    static let channelGetFormat = load("IOReportChannelGetFormat", as: ChannelFormatFn.self)

    static let formatSimple: Int32 = 1
    static let formatState: Int32 = 2

    static var isAvailable: Bool {
        copyAllChannels != nil &&
        createSubscription != nil &&
        createSamples != nil &&
        createSamplesDelta != nil &&
        channelGetGroup != nil &&
        channelGetSubGroup != nil &&
        channelGetChannelName != nil &&
        simpleGetIntegerValue != nil
    }

    static func channelsArray(from dictionary: CFDictionary) -> NSArray? {
        (dictionary as NSDictionary)["IOReportChannels"] as? NSArray
    }
}

// MARK: - Values

struct SoCPowerSample {
    var eCPUWatts: Double = 0
    var pCPUWatts: Double = 0
    var cpuWatts: Double = 0
    var gpuWatts: Double = 0
    var aneWatts: Double = 0
    var dramWatts: Double = 0
    var measuredSocWatts: Double? = nil

    var socWatts: Double { measuredSocWatts ?? (cpuWatts + gpuWatts + aneWatts + dramWatts) }
}

struct BandwidthSample {
    var cpuGBs: Double = 0
    var gpuGBs: Double = 0
    var mediaGBs: Double = 0
    var otherGBs: Double = 0
    var measuredTotalGBs: Double? = nil
    var isEstimated: Bool = false

    var totalGBs: Double { measuredTotalGBs ?? (cpuGBs + gpuGBs + mediaGBs + otherGBs) }
}

struct LiveCPUClockSample {
    var eFreqMHz: Double = 0
    var pFreqMHz: Double = 0
}

struct LiveGPUSample {
    var usagePercent: Double?
    var freqMHz: Double = 0
}

// MARK: - Sensor catalog (exelban/stats via SiliconScope, MIT)

enum AppleSiliconGen: Sendable {
    case m1, m2, m3, m4, m5, a18, unknown
}

enum SensorCatalog {
    static func detectGeneration(from brand: String? = nil) -> AppleSiliconGen {
        let brand = brand ?? {
            var size = 0
            guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "" }
            var buffer = [CChar](repeating: 0, count: size)
            guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "" }
            if let null = buffer.firstIndex(of: 0) {
                return String(decoding: buffer[..<null].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            return String(decoding: buffer.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }()
        if brand.contains("Apple A18") { return .a18 }
        guard let r = brand.range(of: "Apple M"),
              let digit = brand[r.upperBound...].first,
              let n = Int(String(digit)) else { return .unknown }
        switch n {
        case 1: return .m1
        case 2: return .m2
        case 3: return .m3
        case 4: return .m4
        case 5: return .m5
        default: return .unknown
        }
    }

    /// Curated core/GPU temp keys. Prefer these over a full SMC scan when present.
    static func curatedCPUKeys(for gen: AppleSiliconGen) -> (efficiency: [String], performance: [String], gpu: [String]) {
        switch gen {
        case .m1:
            return (
                ["Tp09", "Tp0T"],
                ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"],
                ["Tg05", "Tg0D", "Tg0L", "Tg0T"]
            )
        case .m2:
            return (
                ["Tp1h", "Tp1t", "Tp1p", "Tp1l"],
                ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"],
                ["Tg0f", "Tg0j"]
            )
        case .m3:
            return (
                ["Te05", "Te0L", "Te0P", "Te0S"],
                ["Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"],
                ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]
            )
        case .m4:
            return (
                ["Te05", "Te0S", "Te09", "Te0H"],
                ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"],
                ["Tg0G", "Tg0H", "Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"]
            )
        case .m5:
            // Super + P; treat Super as performance-class for averages.
            return (
                [],
                ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K",
                 "Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"],
                ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]
            )
        case .a18, .unknown:
            return ([], [], [])
        }
    }
}

// MARK: - Bandwidth ceiling / bottleneck

enum WorkloadBottleneck: String {
    case idle, gpuActive, bandwidthBound, computeBound, thermalThrottled, memoryPressured

    func label(chinese: Bool) -> String {
        switch self {
        case .idle: return chinese ? "空闲" : "Idle"
        case .gpuActive: return chinese ? "GPU 活跃" : "GPU active"
        case .bandwidthBound: return chinese ? "带宽受限" : "Bandwidth-bound"
        case .computeBound: return chinese ? "算力受限" : "Compute-bound"
        case .thermalThrottled: return chinese ? "热节流" : "Thermal-throttled"
        case .memoryPressured: return chinese ? "内存压力" : "Memory-pressured"
        }
    }

    static func classify(
        memoryCritical: Bool,
        gpuUsageFraction: Double,
        bandwidthGBs: Double,
        achievableGBs: Double,
        throttling: Bool
    ) -> WorkloadBottleneck {
        if memoryCritical { return .memoryPressured }
        if throttling { return .thermalThrottled }
        if gpuUsageFraction < 0.30 { return .idle }
        let bwFraction = achievableGBs > 0 ? bandwidthGBs / achievableGBs : 0
        if bwFraction >= 0.85 { return .bandwidthBound }
        if gpuUsageFraction >= 0.90 { return .computeBound }
        return .gpuActive
    }

    static func bandwidthCeilingGBs(chipName: String, pCoreCount: Int) -> Double {
        let n = chipName.lowercased()
        func has(_ s: String) -> Bool { n.contains(s) }
        if has("m1") {
            if has("ultra") { return 800 }
            if has("max") { return 400 }
            if has("pro") { return 200 }
            return 68
        }
        if has("m2") {
            if has("ultra") { return 800 }
            if has("max") { return 400 }
            if has("pro") { return 200 }
            return 100
        }
        if has("m3") {
            if has("ultra") { return 800 }
            if has("max") { return pCoreCount >= 12 ? 400 : 300 }
            if has("pro") { return 150 }
            return 100
        }
        if has("m4") {
            if has("max") { return pCoreCount >= 12 ? 546 : 410 }
            if has("pro") { return 273 }
            return 120
        }
        if has("m5") {
            if has("ultra") { return 0 }
            if has("max") { return 614 }
            if has("pro") { return 307 }
            return 153
        }
        return 0
    }
}

// MARK: - DVFS tables

enum AppleSiliconDVFS {
    /// Reads voltage-states* as MHz. M4 CPU tables may be KHz — self-correct when max < 100.
    static func freqsMHz(key: String) -> [Double] {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleARMIODevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var freqs: [Double] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = properties?.takeRetainedValue() as NSDictionary?,
               let data = dict[key] as? Data {
                data.withUnsafeBytes { raw in
                    let words = raw.bindMemory(to: UInt32.self)
                    var i = 0
                    while i + 1 < words.count {
                        let hz = words[i]
                        if hz != 0 { freqs.append(Double(hz) / 1_000_000.0) }
                        i += 2
                    }
                }
                IOObjectRelease(entry)
                break
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        if let maxFreq = freqs.max(), maxFreq > 0, maxFreq < 100 {
            freqs = freqs.map { $0 * 1000 }
        }
        return freqs
    }
}

// MARK: - SoC power

final class SoCPowerIOReportSampler: @unchecked Sendable {
    private let subscription: UnsafeRawPointer
    private let sampleLock = NSLock()
    private let channels: CFMutableDictionary
    private var previousSample: CFDictionary?
    private var previousSampleUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
    private let isA18: Bool
    private let smc: SMCReader?

    init?() {
        guard IOReportRuntime.isAvailable,
              let copyInGroup = IOReportRuntime.copyChannelsInGroup,
              let createSubscription = IOReportRuntime.createSubscription,
              let createSamples = IOReportRuntime.createSamples,
              let energy = copyInGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, energy)
        else { return nil }

        if let pmp = copyInGroup("PMP" as CFString, "Energy Counters" as CFString, 0, 0, 0)?.takeRetainedValue(),
           let pmpMutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, pmp) {
            IOReportRuntime.mergeChannels?(mutable, pmpMutable, nil)
        }

        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = createSubscription(nil, mutable, &subscribed, 0, nil) else { return nil }
        subscription = sub
        channels = subscribed?.takeRetainedValue() ?? mutable
        isA18 = SensorCatalog.detectGeneration() == .a18
        smc = isA18 ? SMCReader() : nil
        previousSample = createSamples(sub, channels, nil)?.takeRetainedValue()
        previousSampleUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
    }

    deinit {
        CFReleaseShim(Unmanaged<CFTypeRef>.fromOpaque(subscription).takeUnretainedValue())
    }

    func sample() -> SoCPowerSample {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard let createSamples = IOReportRuntime.createSamples,
              let createDelta = IOReportRuntime.createSamplesDelta,
              let channelGetGroup = IOReportRuntime.channelGetGroup,
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let channelGetUnitLabel = IOReportRuntime.channelGetUnitLabel,
              let simpleGet = IOReportRuntime.simpleGetIntegerValue,
              let current = createSamples(subscription, channels, nil)?.takeRetainedValue()
        else { return SoCPowerSample() }

        let nowUptime = DispatchTime.now().uptimeNanoseconds
        let seconds = max(Double(nowUptime &- previousSampleUptimeNanoseconds) / 1_000_000_000.0, 0.05)
        defer {
            previousSample = current
            previousSampleUptimeNanoseconds = nowUptime
        }
        guard let previous = previousSample,
              let delta = createDelta(previous, current, nil)?.takeRetainedValue(),
              let items = IOReportRuntime.channelsArray(from: delta)
        else { return SoCPowerSample() }

        var result = SoCPowerSample()
        var pmpE = 0.0, pmpP = 0.0, pmpG = 0.0, pmpA = 0.0, pmpD = 0.0
        var sawEnergyModelANE = false

        for case let item as NSDictionary in items {
            let cf = item as CFDictionary
            if let format = IOReportRuntime.channelGetFormat?(cf), format != IOReportRuntime.formatSimple {
                continue
            }
            let group = channelGetGroup(cf)?.takeUnretainedValue() as String? ?? ""
            let name = channelGetChannelName(cf)?.takeUnretainedValue() as String? ?? ""
            let unit = channelGetUnitLabel(cf)?.takeUnretainedValue() as String? ?? "mJ"
            let rawEnergy = max(simpleGet(cf, 0), 0)
            let watts = Self.energyJoules(rawValue: rawEnergy, unit: unit) / seconds

            if group == "Energy Model" {
                if name == "CPU Energy" {
                    result.cpuWatts += watts
                } else if name.hasSuffix("_CPU") {
                    if name.hasPrefix("EACC") { result.eCPUWatts += watts }
                    else if name.hasPrefix("PACC") { result.pCPUWatts += watts }
                } else if name.hasPrefix("GPU"), name != "GPU Energy" {
                    result.gpuWatts += watts
                } else if name.hasPrefix("ANE") {
                    result.aneWatts += watts
                    sawEnergyModelANE = true
                } else if name.hasPrefix("DRAM") {
                    result.dramWatts += watts
                }
            } else if group == "PMP" {
                let subgroup = channelGetSubGroup(cf)?.takeUnretainedValue() as String? ?? ""
                guard subgroup == "Energy Counters" else { continue }
                switch name {
                case "ANE": pmpA += watts
                case "GPU", "GPU SRAM": pmpG += watts
                case "DRAM": pmpD += watts
                case "ECPU": pmpE += watts
                case "PCPU": pmpP += watts
                default: break
                }
            }
        }

        if !sawEnergyModelANE, result.aneWatts == 0 { result.aneWatts = pmpA }
        if result.gpuWatts == 0 { result.gpuWatts = pmpG }
        if result.dramWatts == 0 { result.dramWatts = pmpD }
        if result.eCPUWatts == 0 { result.eCPUWatts = pmpE }
        if result.pCPUWatts == 0 { result.pCPUWatts = pmpP }
        if result.cpuWatts == 0 { result.cpuWatts = pmpE + pmpP }

        if isA18 {
            if let pstr = smc?.readNumericValue(for: "PSTR") { result.measuredSocWatts = pstr }
            if let cpu = smc?.readNumericValue(for: "PZC0") { result.cpuWatts = cpu }
        }
        return result
    }

    private static func energyJoules(rawValue: Int64, unit: String) -> Double {
        let normalized = unit.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let value = Double(max(rawValue, 0))
        switch normalized {
        case "j", "joule", "joules": return value
        case "mj": return value / 1_000.0
        case "uj", "µj", "μj": return value / 1_000_000.0
        case "nj": return value / 1_000_000_000.0
        case "pj": return value / 1_000_000_000_000.0
        default: return value / 1_000.0
        }
    }
}

// MARK: - Bandwidth

final class BandwidthIOReportSampler: @unchecked Sendable {
    private enum Mode { case a18Simple, amcStatsSimple, pmpHistogram }

    private let sampleLock = NSLock()
    private let mode: Mode
    private let subscription: UnsafeRawPointer
    private let channels: CFMutableDictionary
    private var previousSample: CFDictionary?
    private var previousSampleUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds

    init?() {
        guard IOReportRuntime.isAvailable,
              let copyInGroup = IOReportRuntime.copyChannelsInGroup,
              let createSubscription = IOReportRuntime.createSubscription,
              let createSamples = IOReportRuntime.createSamples
        else { return nil }

        let isA18 = SensorCatalog.detectGeneration() == .a18
        if isA18 {
            guard let ch = copyInGroup("PMP" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
                  let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch),
                  let pair = Self.subscribe(mutable, createSubscription)
            else { return nil }
            mode = .a18Simple
            subscription = pair.0
            channels = pair.1
        } else if let ch = copyInGroup("AMC Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
                  let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch),
                  let pair = Self.subscribe(mutable, createSubscription) {
            mode = .amcStatsSimple
            subscription = pair.0
            channels = pair.1
        } else if let ch = copyInGroup("PMP" as CFString, "DCS BW" as CFString, 0, 0, 0)?.takeRetainedValue(),
                  let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch),
                  let pair = Self.subscribe(mutable, createSubscription) {
            mode = .pmpHistogram
            subscription = pair.0
            channels = pair.1
        } else {
            return nil
        }

        previousSample = createSamples(subscription, channels, nil)?.takeRetainedValue()
        previousSampleUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
    }

    private static func subscribe(
        _ channels: CFMutableDictionary,
        _ createSubscription: IOReportRuntime.CreateSubscriptionFn
    ) -> (UnsafeRawPointer, CFMutableDictionary)? {
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = createSubscription(nil, channels, &subscribed, 0, nil) else { return nil }
        return (sub, subscribed?.takeRetainedValue() ?? channels)
    }

    deinit {
        CFReleaseShim(Unmanaged<CFTypeRef>.fromOpaque(subscription).takeUnretainedValue())
    }

    func sample() -> BandwidthSample {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard let createSamples = IOReportRuntime.createSamples,
              let createDelta = IOReportRuntime.createSamplesDelta,
              let current = createSamples(subscription, channels, nil)?.takeRetainedValue()
        else { return BandwidthSample() }

        let nowUptime = DispatchTime.now().uptimeNanoseconds
        let seconds = max(Double(nowUptime &- previousSampleUptimeNanoseconds) / 1_000_000_000.0, 0.05)
        defer {
            previousSample = current
            previousSampleUptimeNanoseconds = nowUptime
        }
        guard let previous = previousSample,
              let delta = createDelta(previous, current, nil)?.takeRetainedValue()
        else { return BandwidthSample() }

        switch mode {
        case .a18Simple: return Self.sampleA18(delta: delta, seconds: seconds)
        case .amcStatsSimple: return Self.sampleAMC(delta: delta, seconds: seconds)
        case .pmpHistogram: return Self.samplePMP(delta: delta)
        }
    }

    private static let readWriteSuffixes = [
        " RD/WR + RD/WR", " RD/WR/RDWR", " RD/WR", " RD", " WR"
    ]

    private static func hasReadWriteToken(_ name: String) -> Bool {
        readWriteSuffixes.contains { name.hasSuffix($0) }
    }

    private static func stripReadWriteSuffix(_ name: String) -> String {
        for suffix in readWriteSuffixes where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    private static func contains(_ requestor: String, unitPrefix: String) -> Bool {
        if requestor.hasPrefix(unitPrefix) { return true }
        return requestor.range(of: " " + unitPrefix) != nil
    }

    enum Requestor { case total, cpu, gpu, media, other }

    static func classify(requestor: String) -> Requestor {
        if requestor == "DCS" { return .total }
        if contains(requestor, unitPrefix: "ECPU") || contains(requestor, unitPrefix: "PCPU") { return .cpu }
        if contains(requestor, unitPrefix: "GFX") { return .gpu }
        if contains(requestor, unitPrefix: "VENC") || contains(requestor, unitPrefix: "VDEC")
            || contains(requestor, unitPrefix: "ISP") || contains(requestor, unitPrefix: "JPG")
            || contains(requestor, unitPrefix: "JPEG") || requestor.contains("PRORES")
            || requestor.contains("CODEC") {
            return .media
        }
        return .other
    }

    private static func sampleA18(delta: CFDictionary, seconds: TimeInterval) -> BandwidthSample {
        guard let items = IOReportRuntime.channelsArray(from: delta),
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let simpleGet = IOReportRuntime.simpleGetIntegerValue
        else { return BandwidthSample() }

        var totalBytes = 0.0
        for case let item as NSDictionary in items {
            let cf = item as CFDictionary
            let subgroup = channelGetSubGroup(cf)?.takeUnretainedValue() as String? ?? ""
            guard subgroup == "DRAM BW" else { continue }
            let name = (channelGetChannelName(cf)?.takeUnretainedValue() as String? ?? "").uppercased()
            guard name.hasSuffix(" RD") || name.hasSuffix(" WR") else { continue }
            totalBytes += Double(max(simpleGet(cf, 0), 0))
        }
        var result = BandwidthSample()
        result.measuredTotalGBs = (totalBytes / seconds) / 1_000_000_000.0
        return result
    }

    private static func sampleAMC(delta: CFDictionary, seconds: TimeInterval) -> BandwidthSample {
        guard let items = IOReportRuntime.channelsArray(from: delta),
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let simpleGet = IOReportRuntime.simpleGetIntegerValue
        else { return BandwidthSample() }

        var cpu = 0.0, gpu = 0.0, media = 0.0, total = 0.0
        for case let item as NSDictionary in items {
            let cf = item as CFDictionary
            let subgroup = channelGetSubGroup(cf)?.takeUnretainedValue() as String? ?? ""
            guard subgroup == "Perf Counters" else { continue }
            let name = (channelGetChannelName(cf)?.takeUnretainedValue() as String? ?? "").uppercased()
            guard hasReadWriteToken(name), name.contains("DCS") else { continue }
            let requestor = stripReadWriteSuffix(name)
            let gbs = (Double(max(simpleGet(cf, 0), 0)) / seconds) / 1_000_000_000.0
            switch classify(requestor: requestor) {
            case .total: total += gbs
            case .cpu: cpu += gbs
            case .gpu: gpu += gbs
            case .media: media += gbs
            case .other: break
            }
        }
        var result = BandwidthSample()
        result.cpuGBs = cpu
        result.gpuGBs = gpu
        result.mediaGBs = media
        result.otherGBs = total > 0 ? max(0, total - cpu - gpu - media) : 0
        return result
    }

    private static func parseHistogramBucketGBs(_ stateName: String) -> Double? {
        let trimmed = stateName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.hasSuffix("GB/S") || trimmed.hasSuffix("GBS") else { return nil }
        let numberPart = trimmed
            .replacingOccurrences(of: "GB/S", with: "")
            .replacingOccurrences(of: "GBS", with: "")
            .trimmingCharacters(in: .whitespaces)
        return Double(numberPart)
    }

    static func weightedAverageGBs(_ buckets: [(gbs: Double, residency: UInt64)]) -> Double {
        var sum = 0.0, weight = 0.0
        for b in buckets {
            let w = Double(b.residency)
            sum += b.gbs * w
            weight += w
        }
        return weight > 0 ? sum / weight : 0
    }

    private static func classifyPMPHistogramRequestor(_ name: String) -> Requestor {
        let upper = name.uppercased()
        if upper.hasPrefix("ECPU") || upper.hasPrefix("PCPU") || upper.hasPrefix("CPU") { return .cpu }
        if upper.hasPrefix("GFX") || upper.hasPrefix("GPU") { return .gpu }
        if upper.hasPrefix("ISP") || upper.hasPrefix("JPEG") || upper.hasPrefix("PRORES")
            || upper.hasPrefix("VENC") || upper.hasPrefix("VDEC") || upper.contains("CODEC") {
            return .media
        }
        return .other
    }

    private static func samplePMP(delta: CFDictionary) -> BandwidthSample {
        guard let items = IOReportRuntime.channelsArray(from: delta),
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let stateGetCount = IOReportRuntime.stateGetCount,
              let stateGetName = IOReportRuntime.stateGetNameForIndex,
              let stateGetResidency = IOReportRuntime.stateGetResidency
        else { return BandwidthSample() }

        var cpu = 0.0, gpu = 0.0, media = 0.0, other = 0.0
        for case let item as NSDictionary in items {
            let cf = item as CFDictionary
            let subgroup = channelGetSubGroup(cf)?.takeUnretainedValue() as String? ?? ""
            guard subgroup == "DCS BW" else { continue }
            let name = channelGetChannelName(cf)?.takeUnretainedValue() as String? ?? ""
            let count = stateGetCount(cf)
            var buckets: [(gbs: Double, residency: UInt64)] = []
            for i in 0..<count {
                let stateName = stateGetName(cf, i)?.takeUnretainedValue() as String? ?? ""
                let residency = UInt64(max(0, stateGetResidency(cf, i)))
                if let gbs = parseHistogramBucketGBs(stateName) {
                    buckets.append((gbs, residency))
                }
            }
            let weighted = weightedAverageGBs(buckets)
            switch classifyPMPHistogramRequestor(name) {
            case .cpu: cpu += weighted
            case .gpu: gpu += weighted
            case .media: media += weighted
            case .other, .total: other += weighted
            }
        }
        var result = BandwidthSample()
        result.cpuGBs = cpu
        result.gpuGBs = gpu
        result.mediaGBs = media
        result.otherGBs = other
        result.isEstimated = true
        return result
    }
}

// MARK: - Live CPU complex frequency

final class CPUComplexFreqSampler: @unchecked Sendable {
    private let subscription: UnsafeRawPointer
    private let sampleLock = NSLock()
    private let channels: CFMutableDictionary
    private var previousSample: CFDictionary?
    private let eFreqs: [Double]
    private let pFreqs: [Double]

    init?() {
        guard IOReportRuntime.isAvailable,
              let copyInGroup = IOReportRuntime.copyChannelsInGroup,
              let createSubscription = IOReportRuntime.createSubscription,
              let createSamples = IOReportRuntime.createSamples,
              let ch = copyInGroup("CPU Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch)
        else { return nil }

        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = createSubscription(nil, mutable, &subscribed, 0, nil) else { return nil }
        subscription = sub
        channels = subscribed?.takeRetainedValue() ?? mutable
        eFreqs = AppleSiliconDVFS.freqsMHz(key: "voltage-states1-sram")
        pFreqs = AppleSiliconDVFS.freqsMHz(key: "voltage-states5-sram")
        previousSample = createSamples(sub, channels, nil)?.takeRetainedValue()
    }

    deinit {
        CFReleaseShim(Unmanaged<CFTypeRef>.fromOpaque(subscription).takeUnretainedValue())
    }

    func sample() -> LiveCPUClockSample {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard let createSamples = IOReportRuntime.createSamples,
              let createDelta = IOReportRuntime.createSamplesDelta,
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let stateGetCount = IOReportRuntime.stateGetCount,
              let stateGetName = IOReportRuntime.stateGetNameForIndex,
              let stateGetResidency = IOReportRuntime.stateGetResidency,
              let current = createSamples(subscription, channels, nil)?.takeRetainedValue()
        else { return LiveCPUClockSample() }

        defer { previousSample = current }
        guard let previous = previousSample,
              let delta = createDelta(previous, current, nil)?.takeRetainedValue(),
              let items = IOReportRuntime.channelsArray(from: delta)
        else { return LiveCPUClockSample() }

        var eActive = 0.0, eFreqAcc = 0.0
        var pActive = 0.0, pFreqAcc = 0.0

        for case let item as NSDictionary in items {
            let cf = item as CFDictionary
            if let format = IOReportRuntime.channelGetFormat?(cf), format != IOReportRuntime.formatState {
                continue
            }
            let subgroup = channelGetSubGroup(cf)?.takeUnretainedValue() as String? ?? ""
            guard subgroup == "CPU Complex Performance States" else { continue }
            let name = (channelGetChannelName(cf)?.takeUnretainedValue() as String? ?? "").uppercased()
            let isE = name == "ECPU" || name.hasPrefix("ECPU")
            let isP = name == "PCPU" || name.hasPrefix("PCPU")
            guard isE || isP else { continue }
            let freqs = isE ? eFreqs : pFreqs
            let count = stateGetCount(cf)
            var activeIndex = 0
            for i in 0..<count {
                let residency = Double(stateGetResidency(cf, i))
                let stateName = (stateGetName(cf, i)?.takeUnretainedValue() as String? ?? "").uppercased()
                if stateName == "IDLE" || stateName == "DOWN" || stateName == "OFF" { continue }
                let mhz = activeIndex < freqs.count ? freqs[activeIndex] : (freqs.last ?? 0)
                activeIndex += 1
                if isE {
                    eActive += residency
                    eFreqAcc += residency * mhz
                } else {
                    pActive += residency
                    pFreqAcc += residency * mhz
                }
            }
        }
        return LiveCPUClockSample(
            eFreqMHz: eActive > 0 ? eFreqAcc / eActive : 0,
            pFreqMHz: pActive > 0 ? pFreqAcc / pActive : 0
        )
    }
}

// MARK: - GPU util + frequency (IOReport GPUPH)

final class GPUIOReportSampler: @unchecked Sendable {
    private let subscription: UnsafeRawPointer
    private let sampleLock = NSLock()
    private let channels: CFMutableDictionary
    private var previousSample: CFDictionary?
    private let gpuFreqs: [Double]

    init?() {
        guard IOReportRuntime.isAvailable,
              let createSubscription = IOReportRuntime.createSubscription,
              let createSamples = IOReportRuntime.createSamples
        else { return nil }

        var channelDict: CFMutableDictionary?
        if let copyInGroup = IOReportRuntime.copyChannelsInGroup,
           let groupChannels = copyInGroup("GPU Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
           let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, groupChannels) {
            channelDict = mutable
        } else if let copyAll = IOReportRuntime.copyAllChannels,
                  let all = copyAll(0, 0)?.takeRetainedValue(),
                  let mutable = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, all) {
            channelDict = mutable
        }
        guard let channels = channelDict else { return nil }

        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let subscription = createSubscription(nil, channels, &subscribed, 0, nil) else { return nil }
        self.subscription = subscription
        self.channels = subscribed?.takeRetainedValue() ?? channels
        self.gpuFreqs = AppleSiliconDVFS.freqsMHz(key: "voltage-states9")
        self.previousSample = createSamples(subscription, self.channels, nil)?.takeRetainedValue()
    }

    deinit {
        CFReleaseShim(Unmanaged<CFTypeRef>.fromOpaque(subscription).takeUnretainedValue())
    }

    func sampleUtilizationPercent() -> Double? {
        sample().usagePercent
    }

    func sample() -> LiveGPUSample {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard let createSamples = IOReportRuntime.createSamples,
              let createDelta = IOReportRuntime.createSamplesDelta,
              let stateGetCount = IOReportRuntime.stateGetCount,
              let stateGetName = IOReportRuntime.stateGetNameForIndex,
              let stateGetResidency = IOReportRuntime.stateGetResidency,
              let channelGetGroup = IOReportRuntime.channelGetGroup,
              let channelGetSubGroup = IOReportRuntime.channelGetSubGroup,
              let channelGetChannelName = IOReportRuntime.channelGetChannelName,
              let current = createSamples(subscription, channels, nil)?.takeRetainedValue()
        else { return LiveGPUSample() }

        defer { previousSample = current }
        guard let previous = previousSample,
              let delta = createDelta(previous, current, nil)?.takeRetainedValue(),
              let channelArray = IOReportRuntime.channelsArray(from: delta)
        else { return LiveGPUSample() }

        for case let item as NSDictionary in channelArray {
            let cfItem = item as CFDictionary
            let group = channelGetGroup(cfItem)?.takeUnretainedValue() as String? ?? ""
            let subgroup = channelGetSubGroup(cfItem)?.takeUnretainedValue() as String? ?? ""
            let channel = channelGetChannelName(cfItem)?.takeUnretainedValue() as String? ?? ""
            guard group == "GPU Stats",
                  subgroup == "GPU Performance States",
                  channel == "GPUPH"
            else { continue }

            let count = stateGetCount(cfItem)
            guard count > 0 else { continue }
            var total: Double = 0
            var active: Double = 0
            var freqAcc: Double = 0
            var activeIndex = 0
            for index in 0..<count {
                let residency = Double(stateGetResidency(cfItem, index))
                total += residency
                let name = (stateGetName(cfItem, index)?.takeUnretainedValue() as String? ?? "").uppercased()
                if name == "OFF" || name == "IDLE" || name == "DOWN" { continue }
                let mhz = activeIndex < gpuFreqs.count ? gpuFreqs[activeIndex] : (gpuFreqs.last ?? 0)
                activeIndex += 1
                active += residency
                freqAcc += residency * mhz
            }
            guard total > 0 else { return LiveGPUSample() }
            return LiveGPUSample(
                usagePercent: min(max(active / total * 100, 0), 100),
                freqMHz: active > 0 ? freqAcc / active : 0
            )
        }
        return LiveGPUSample()
    }
}

// MARK: - HID name helpers

enum HIDSensorLabel {
    /// eACC/pACC/GPU HID product names → friendly category.
    static func classify(_ raw: String) -> (isCPU: Bool, isGPU: Bool, isEfficiency: Bool, isPerformance: Bool) {
        let n = raw.lowercased()
        if n.hasPrefix("eacc") || n.contains("eacc mtr") {
            return (true, false, true, false)
        }
        if n.hasPrefix("pacc") || n.contains("pacc mtr") {
            return (true, false, false, true)
        }
        if n.hasPrefix("gpu") || n.contains("gpu mtr") {
            return (false, true, false, false)
        }
        if n.contains("gpu") { return (false, true, false, false) }
        return (false, false, false, false)
    }
}

// MARK: - Formatting helpers used by SystemMonitor

enum HardwareDisplay {
    static func mhzToGHzText(_ mhz: Double) -> String {
        guard mhz > 0 else { return "--" }
        return String(format: "%.2f GHz", mhz / 1000.0)
    }

    static func gbs(_ value: Double) -> String {
        if value >= 100 { return String(format: "%.0f GB/s", value) }
        if value >= 10 { return String(format: "%.1f GB/s", value) }
        return String(format: "%.2f GB/s", value)
    }
}
