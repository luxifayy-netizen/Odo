// INPUT: Raw UTF-8 ISO-8601/RFC-3339 timestamps, numeric epoch values, Date values, and filesystem directory paths.
// OUTPUT: Thread-safe zero-allocation ISO-8601 parser/formatter, fast YYYY-MM-DD dayKey formatter, unified parseDateAny, and POSIX opendir/fstatat directory scanner.
// POS: Shared high-throughput date & POSIX filesystem primitives in Sources/TokenMonitorCore/Utilities/DateParsing.swift.

import Darwin
import Foundation

public enum DateParsing {
    @inline(__always)
    public static func daysFromCivil(year y0: Int, month m: Int, day d: Int) -> Int64 {
        let y = Int64(m <= 2 ? y0 - 1 : y0), era = (y >= 0 ? y : y - 399) / 400
        let yoe = UInt64(y - era * 400), doy = (153 * UInt64(m > 2 ? m - 3 : m + 9) + 2) / 5 + UInt64(d - 1)
        return era * 146_097 + Int64(yoe * 365 + yoe / 4 - yoe / 100 + doy) - 719_468
    }

    @inline(__always)
    public static func civilFromDays(_ z0: Int64) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, doe = UInt64(z - era * 146_097)
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365, y = Int64(yoe) + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let d = Int(doy - (153 * mp + 2) / 5 + 1), m = Int(mp < 10 ? mp + 3 : mp - 9)
        return (Int(y + (m <= 2 ? 1 : 0)), m, d)
    }

    @inline(__always) private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month { case 2: return ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28; case 4, 6, 9, 11: return 30; default: return 31 }
    }

    @inline(__always) private static func digit2(_ p: UnsafePointer<UInt8>, _ i: Int) -> Int? {
        let a = p[i], b = p[i + 1]
        return (a >= 0x30 && a <= 0x39 && b >= 0x30 && b <= 0x39) ? Int(a - 0x30) * 10 + Int(b - 0x30) : nil
    }

    public static func parseISOBytes(_ ptr: UnsafePointer<UInt8>, _ len: Int) -> Date? {
        var s = 0, e = len
        while s < e && (ptr[s] == 0x20 || ptr[s] == 0x09 || ptr[s] == 0x0D || ptr[s] == 0x0A) { s += 1 }
        while e > s && (ptr[e - 1] == 0x20 || ptr[e - 1] == 0x09 || ptr[e - 1] == 0x0D || ptr[e - 1] == 0x0A) { e -= 1 }
        let n = e - s; guard n >= 20 else { return nil }
        let p = ptr.advanced(by: s)
        guard p[4] == 0x2D, p[7] == 0x2D, (p[10] == 0x54 || p[10] == 0x74 || p[10] == 0x20), p[13] == 0x3A, p[16] == 0x3A,
              let yHi = digit2(p, 0), let yLo = digit2(p, 2), let mo = digit2(p, 5), let dy = digit2(p, 8),
              let hr = digit2(p, 11), let mn = digit2(p, 14), let sc = digit2(p, 17) else { return nil }
        let yr = yHi * 100 + yLo
        guard (1...12).contains(mo), (1...daysInMonth(year: yr, month: mo)).contains(dy), (0...23).contains(hr), (0...59).contains(mn), (0...60).contains(sc) else { return nil }

        var idx = 19, frac = 0.0
        if idx < n && (p[idx] == 0x2E || p[idx] == 0x2C) {
            idx += 1; var scale = 0.1, digits = 0
            while idx < n, p[idx] >= 0x30, p[idx] <= 0x39 { if digits < 9 { frac += Double(p[idx] - 0x30) * scale; scale *= 0.1 }; digits += 1; idx += 1 }
            guard digits > 0 else { return nil }
        }
        guard idx < n else { return nil }
        var tzOff: Int64 = 0, tzB = p[idx]
        if tzB == 0x5A || tzB == 0x7A { idx += 1 }
        else if tzB == 0x2B || tzB == 0x2D {
            let sign: Int64 = tzB == 0x2D ? -1 : 1; idx += 1
            guard idx + 1 < n, let tzH = digit2(p, idx), tzH <= 23 else { return nil }; idx += 2
            var tzM = 0; if idx < n && p[idx] == 0x3A { idx += 1 }
            if idx + 1 < n, let m = digit2(p, idx) { guard m <= 59 else { return nil }; tzM = m; idx += 2 }
            tzOff = sign * Int64(tzH * 3600 + tzM * 60)
        } else { return nil }
        guard idx == n else { return nil }
        let whole = daysFromCivil(year: yr, month: mo, day: dy) * 86_400 + Int64(hr * 3600 + mn * 60 + min(59, sc)) - tzOff
        return Date(timeIntervalSince1970: Double(whole) + frac)
    }

    public static func parseISO(_ raw: String?) -> Date? {
        guard var s = raw, !s.isEmpty else { return nil }
        return s.withUTF8 { buf in buf.baseAddress.flatMap { parseISOBytes($0, buf.count) } }
    }

    public static func parseDateAny(_ raw: Any?) -> Date? {
        if let n = raw as? NSNumber {
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue > 0 else { return nil }
            return Date(timeIntervalSince1970: n.doubleValue > 10_000_000_000 ? n.doubleValue / 1000.0 : n.doubleValue)
        }
        if let s = raw as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let v = Double(t), v.isFinite, v > 0 { return Date(timeIntervalSince1970: v > 10_000_000_000 ? v / 1000.0 : v) }
            return parseISO(t)
        }
        return nil
    }

    public static func formatISO(_ date: Date) -> String {
        let ep = date.timeIntervalSince1970; guard ep.isFinite else { return "1970-01-01T00:00:00.000Z" }
        let totalMs = Int64((ep * 1000.0).rounded())
        var sec = totalMs / 1000, ms = Int(totalMs % 1000); if ms < 0 { ms += 1000; sec -= 1 }
        var day = sec / 86_400, rem = Int(sec % 86_400); if rem < 0 { rem += 86_400; day -= 1 }
        let (y, m, d) = civilFromDays(day), yr = max(0, min(9999, y)), hh = rem / 3600, mm = (rem % 3600) / 60, ss = rem % 60
        return String(decoding: [
            UInt8(0x30 + (yr / 1000) % 10), UInt8(0x30 + (yr / 100) % 10), UInt8(0x30 + (yr / 10) % 10), UInt8(0x30 + yr % 10), 0x2D,
            UInt8(0x30 + m / 10), UInt8(0x30 + m % 10), 0x2D, UInt8(0x30 + d / 10), UInt8(0x30 + d % 10), 0x54,
            UInt8(0x30 + hh / 10), UInt8(0x30 + hh % 10), 0x3A, UInt8(0x30 + mm / 10), UInt8(0x30 + mm % 10), 0x3A,
            UInt8(0x30 + ss / 10), UInt8(0x30 + ss % 10), 0x2E, UInt8(0x30 + (ms / 100) % 10), UInt8(0x30 + (ms / 10) % 10), UInt8(0x30 + ms % 10), 0x5A
        ], as: UTF8.self)
    }

    public static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let ep = date.timeIntervalSince1970; guard ep.isFinite else { return "1970-01-01" }
        let tz = calendar.timeZone
        if calendar.identifier == .gregorian && tz.nextDaylightSavingTimeTransition == nil {
            let sec = Int64(floor(ep)) + Int64(tz.secondsFromGMT(for: date))
            let (y, m, d) = civilFromDays(sec / 86_400 - (sec % 86_400 < 0 ? 1 : 0))
            return formatDayKeyASCII(year: y, month: m, day: d)
        }
        if tz == TimeZone.current && calendar.identifier == .gregorian {
            var t = time_t(floor(ep)), tmVal = tm()
            if localtime_r(&t, &tmVal) != nil { return formatDayKeyASCII(year: Int(tmVal.tm_year) + 1900, month: Int(tmVal.tm_mon) + 1, day: Int(tmVal.tm_mday)) }
        }
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return formatDayKeyASCII(year: comps.year ?? 1970, month: comps.month ?? 1, day: comps.day ?? 1)
    }

    public static func parseDayKeyDays(_ dayKey: String) -> Int64? {
        var s = dayKey
        return s.withUTF8 { buf in
            guard buf.count == 10, let p = buf.baseAddress, p[4] == 0x2D, p[7] == 0x2D,
                  let yHi = digit2(p, 0), let yLo = digit2(p, 2), let m = digit2(p, 5), let d = digit2(p, 8) else { return nil }
            let y = yHi * 100 + yLo
            return ((1...12).contains(m) && (1...daysInMonth(year: y, month: m)).contains(d)) ? daysFromCivil(year: y, month: m, day: d) : nil
        }
    }

    @inline(__always)
    public static func formatDayKeyASCII(year: Int, month: Int, day: Int) -> String {
        let y = max(0, min(9999, year)), m = max(1, min(12, month)), d = max(1, min(31, day))
        return String(decoding: [
            UInt8(0x30 + (y / 1000) % 10), UInt8(0x30 + (y / 100) % 10), UInt8(0x30 + (y / 10) % 10), UInt8(0x30 + y % 10), 0x2D,
            UInt8(0x30 + m / 10), UInt8(0x30 + m % 10), 0x2D, UInt8(0x30 + d / 10), UInt8(0x30 + d % 10)
        ], as: UTF8.self)
    }
}

enum POSIXFileScan {
    struct Entry: Sendable {
        let name, path: String; let isDirectory, isRegularFile: Bool; let fileSize: UInt64; let mtimeSeconds: Double
        var mtimeEpochMs: Int64 { Int64(mtimeSeconds * 1000.0) }
    }

    static func listDirectory(_ dirPath: String, suffixFilter: [String]? = nil) -> [Entry] {
        guard let dir = opendir(dirPath) else { return [] }
        defer { closedir(dir) }
        let dfd = dirfd(dir), prefix = dirPath.hasSuffix("/") ? dirPath : (dirPath + "/")
        var out: [Entry] = []
        while let ent = readdir(dir) {
            let nLen = Int(ent.pointee.d_namlen); guard nLen > 0 else { continue }
            let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: UInt8.self, capacity: nLen) { u8 in u8[0] == 0x2E ? "" : String(decoding: UnsafeBufferPointer(start: u8, count: nLen), as: UTF8.self) }
            }
            guard !name.isEmpty, suffixFilter == nil || suffixFilter!.contains(where: { name.hasSuffix($0) }) else { continue }
            var st = stat(); guard fstatat(dfd, name, &st, 0) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            out.append(Entry(name: name, path: prefix + name, isDirectory: mode == S_IFDIR, isRegularFile: mode == S_IFREG, fileSize: UInt64(max(0, st.st_size)), mtimeSeconds: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9))
        }
        return out
    }

    static func statFile(_ path: String) -> (isRegularFile: Bool, isDirectory: Bool, size: UInt64, mtimeSeconds: Double)? {
        var st = stat(); guard stat(path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        return (mode == S_IFREG, mode == S_IFDIR, UInt64(max(0, st.st_size)), Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) * 1e-9)
    }

    static func walkRegularFiles(under rootPath: String, suffixes: [String], minMtimeSeconds: Double) -> [Entry] {
        var result: [Entry] = [], stack = [rootPath]
        while let dir = stack.popLast() {
            for e in listDirectory(dir) {
                if e.isDirectory { stack.append(e.path) }
                else if e.isRegularFile, e.fileSize > 0, e.mtimeSeconds >= minMtimeSeconds, suffixes.contains(where: { e.name.hasSuffix($0) }) { result.append(e) }
            }
        }
        return result
    }
}
