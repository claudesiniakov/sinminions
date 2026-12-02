import Foundation
import Darwin

/// Сколько ресурсов потребляет сам процесс приложения.
public struct AppUsage: Equatable, Sendable {
    /// Доля процессорного времени за интервал: 0,25 — четверть одного ядра.
    /// Может быть больше 1, если работают несколько потоков.
    public var cpuFraction: Double
    public var residentBytes: UInt64

    public init(cpuFraction: Double = 0, residentBytes: UInt64 = 0) {
        self.cpuFraction = cpuFraction
        self.residentBytes = residentBytes
    }
}

public enum ProcessUsage {
    /// Процессорное время и физическая память своего процесса.
    /// `proc_pid_rusage` для собственного pid доступен без root.
    public static func read(pid: pid_t = getpid()) -> (cpuSeconds: Double, residentBytes: UInt64)? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer -> Int32 in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
            }
        }
        guard status == 0 else { return nil }
        let cpu = (Double(info.ri_user_time) + Double(info.ri_system_time)) / 1_000_000_000
        return (cpu, UInt64(max(info.ri_phys_footprint, 0)))
    }
}

/// Считает долю процессора между соседними замерами: время процесса делится на прошедшее время.
public struct AppUsageMeter: Equatable, Sendable {
    private var lastCPU: Double?
    private var lastTime: Double?

    public init() {}

    public mutating func reset() {
        lastCPU = nil
        lastTime = nil
    }

    public mutating func sample(at now: Double, cpuSeconds: Double, residentBytes: UInt64) -> AppUsage {
        defer {
            lastCPU = cpuSeconds
            lastTime = now
        }
        guard let lastCPU, let lastTime, now > lastTime else {
            return AppUsage(cpuFraction: 0, residentBytes: residentBytes)
        }
        let wall = now - lastTime
        let cpu = max(cpuSeconds - lastCPU, 0)
        return AppUsage(cpuFraction: wall > 0 ? cpu / wall : 0, residentBytes: residentBytes)
    }
}
