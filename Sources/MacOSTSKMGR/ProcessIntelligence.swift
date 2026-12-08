import SwiftUI
import AppKit
import Darwin
import Foundation

struct ProcessIdentity: Hashable {
    let pid: Int32
    let startSeconds: UInt64
}

enum ProcessInspectionError: Error, Equatable {
    case accessDenied
    case unavailable
    case notFound
}

struct ProcessOpenFileRow: Identifiable {
    let id: String
    let fd: Int32
    let kind: String
    let detail: String
}

struct ProcessVisibleRow: Identifiable {
    let row: ProcessRowData
    let isChild: Bool
    var id: Int32 { row.pid }
}

enum ProcessTablePresentation {
    static func visibleRows(
        in sections: [ProcessSectionData],
        collapsedSections: Set<ProcessSectionKind>,
        collapsedHelpers: Set<Int32>,
        filter: String
    ) -> [(section: ProcessSectionData, rows: [ProcessVisibleRow])] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        return sections.map { section in
            let rows: [ProcessVisibleRow]
            if collapsedSections.contains(section.kind) {
                rows = []
            } else {
                rows = section.rows.flatMap { parent in
                    visibleRows(for: parent, collapsedHelpers: collapsedHelpers, query: query)
                }
            }
            return (section, rows)
        }
    }

    static func matches(_ row: ProcessRowData, query: String) -> Bool {
        matches(name: row.name, userName: row.userName, pid: row.pid, query: query)
    }

    static func matches(name: String, userName: String, pid: Int32, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if name.localizedCaseInsensitiveContains(trimmed) { return true }
        if userName.localizedCaseInsensitiveContains(trimmed) { return true }
        if String(pid).contains(trimmed) { return true }
        return false
    }

    private static func visibleRows(
        for parent: ProcessRowData,
        collapsedHelpers: Set<Int32>,
        query: String
    ) -> [ProcessVisibleRow] {
        let parentMatches = matches(parent, query: query)
        let matchingChildren = parent.children.filter { matches($0, query: query) }
        let hasMatchingChild = !matchingChildren.isEmpty
        if !query.isEmpty && !parentMatches && !hasMatchingChild {
            return []
        }

        var rows = [ProcessVisibleRow(row: parent, isChild: false)]
        let children: [ProcessRowData]
        if query.isEmpty {
            let expanded = parent.isParent && !collapsedHelpers.contains(parent.pid)
            children = expanded ? parent.children : []
        } else if parentMatches {
            children = parent.children
        } else {
            children = matchingChildren
        }
        rows.append(contentsOf: children.map { ProcessVisibleRow(row: $0, isChild: true) })
        return rows
    }
}

enum ProcessTreeBuilder {
    static let ignoredOwnerNames: Set<String> = ["kernel_task", "launchd"]

    static func groupedSections(
        rowsByPID: [Int32: ProcessRowData],
        appPIDs: [Int32],
        appBundlePaths: [Int32: String],
        language: AppLanguage
    ) -> [ProcessSectionData] {
        let appPIDSet = Set(appPIDs)
        var childrenByApp: [Int32: [ProcessRowData]] = [:]
        var assigned = Set<Int32>()

        for (pid, row) in rowsByPID {
            guard !appPIDSet.contains(pid) else { continue }
            guard pid > 1 else { continue }
            guard let owner = owningApp(
                for: pid,
                rowsByPID: rowsByPID,
                appPIDSet: appPIDSet,
                appBundlePaths: appBundlePaths
            ) else { continue }
            childrenByApp[owner, default: []].append(row)
            assigned.insert(pid)
        }

        let appRows: [ProcessRowData] = appPIDs.compactMap { pid in
            guard var row = rowsByPID[pid] else { return nil }
            let children = (childrenByApp[pid] ?? []).sorted(by: processRowSort)
            if !children.isEmpty {
                row = row.groupingParent(children: children, language: language)
            }
            return row
        }

        let background = rowsByPID.values
            .filter { pidIsBackground($0.pid, appPIDSet: appPIDSet, assigned: assigned) }
            .sorted(by: processRowSort)

        return [
            ProcessSectionData(kind: .apps, rows: appRows),
            ProcessSectionData(kind: .background, rows: background)
        ]
    }

    static func descendantPIDs(of pid: Int32, parentByPID: [Int32: Int32]) -> [Int32] {
        var children: [Int32: [Int32]] = [:]
        for (child, parent) in parentByPID where parent > 0 {
            children[parent, default: []].append(child)
        }
        var result: [Int32] = []
        var stack = children[pid] ?? []
        var seen = Set<Int32>()
        while let current = stack.popLast() {
            guard seen.insert(current).inserted else { continue }
            result.append(current)
            stack.append(contentsOf: children[current] ?? [])
        }
        return result
    }

    private static func pidIsBackground(_ pid: Int32, appPIDSet: Set<Int32>, assigned: Set<Int32>) -> Bool {
        !appPIDSet.contains(pid) && !assigned.contains(pid)
    }

    private static func owningApp(
        for pid: Int32,
        rowsByPID: [Int32: ProcessRowData],
        appPIDSet: Set<Int32>,
        appBundlePaths: [Int32: String]
    ) -> Int32? {
        guard let row = rowsByPID[pid] else { return nil }
        if isIgnoredOwner(row) { return nil }

        var seen: Set<Int32> = [pid]
        var current = row.parentPID
        while let parentPID = current, parentPID > 1, seen.insert(parentPID).inserted {
            guard let parent = rowsByPID[parentPID] else { break }
            if isIgnoredOwner(parent) { break }
            if appPIDSet.contains(parentPID) {
                return parentPID
            }
            current = parent.parentPID
        }

        let path = row.path
        guard !path.isEmpty else { return nil }
        var best: (pid: Int32, length: Int)?
        for (appPID, bundlePath) in appBundlePaths {
            guard !bundlePath.isEmpty else { continue }
            let prefix = bundlePath.hasSuffix("/") ? bundlePath : bundlePath + "/"
            if path == bundlePath || path.hasPrefix(prefix) {
                if best == nil || bundlePath.count > best!.length {
                    best = (appPID, bundlePath.count)
                }
            }
        }
        return best?.pid
    }

    private static func isIgnoredOwner(_ row: ProcessRowData) -> Bool {
        row.pid <= 1 || ignoredOwnerNames.contains(row.name)
    }

    private static func processRowSort(_ lhs: ProcessRowData, _ rhs: ProcessRowData) -> Bool {
        if abs(lhs.cpuPercent - rhs.cpuPercent) > 0.05 {
            return lhs.cpuPercent > rhs.cpuPercent
        }
        return lhs.memoryBytes > rhs.memoryBytes
    }
}

enum ProcessInspector {
    static func commandLine(pid: Int32) -> Result<String, ProcessInspectionError> {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        if sysctl(&mib, 3, nil, &size, nil, 0) != 0 {
            return .failure(mapErrno(errno))
        }
        guard size > 4 else { return .failure(.unavailable) }
        var buffer = [CChar](repeating: 0, count: size)
        let result = buffer.withUnsafeMutableBufferPointer { pointer in
            sysctl(&mib, 3, pointer.baseAddress, &size, nil, 0)
        }
        if result != 0 {
            return .failure(mapErrno(errno))
        }

        return buffer.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return .failure(.unavailable) }
            let argc = base.withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }
            guard argc > 0 else { return .success("") }
            var offset = 4
            while offset < size && base[offset] != 0 { offset += 1 }
            while offset < size && base[offset] == 0 { offset += 1 }
            var arguments: [String] = []
            arguments.reserveCapacity(Int(argc))
            for _ in 0..<argc {
                if offset >= size { break }
                let start = offset
                while offset < size && base[offset] != 0 { offset += 1 }
                if offset > start {
                    arguments.append(String(cString: base + start))
                }
                offset += 1
            }
            return .success(arguments.joined(separator: " "))
        }
    }

    static func openFiles(pid: Int32) -> Result<[ProcessOpenFileRow], ProcessInspectionError> {
        let listSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        if listSize <= 0 {
            return .failure(mapErrno(errno))
        }
        let recordSize = 8
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(Int(listSize), recordSize), alignment: 4)
        defer { raw.deallocate() }
        let written = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw, listSize)
        if written <= 0 {
            return .failure(mapErrno(errno))
        }
        let actualCount = Int(written) / recordSize
        var rows: [ProcessOpenFileRow] = []
        rows.reserveCapacity(actualCount)
        for index in 0..<actualCount {
            let fd = raw.load(fromByteOffset: index * recordSize, as: Int32.self)
            let type = raw.load(fromByteOffset: index * recordSize + 4, as: UInt32.self)
            let parsed = describe(fd: fd, type: type, pid: pid)
            rows.append(
                ProcessOpenFileRow(
                    id: "\(pid)-\(fd)-\(index)",
                    fd: fd,
                    kind: parsed.kind,
                    detail: parsed.detail
                )
            )
        }
        return .success(rows)
    }

    private static func describe(fd: Int32, type: UInt32, pid: Int32) -> (kind: String, detail: String) {
        switch type {
        case 1:
            if let path = vnodePath(pid: pid, fd: fd) {
                return ("File", path)
            }
            return ("File", "fd \(fd)")
        case 2:
            return ("Socket", socketDetail(pid: pid, fd: fd) ?? "fd \(fd)")
        case 6:
            return ("Pipe", "fd \(fd)")
        case 5:
            return ("Kqueue", "fd \(fd)")
        default:
            return ("Other", "fd \(fd)")
        }
    }

    private static func vnodePath(pid: Int32, fd: Int32) -> String? {
        let size = 1200
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let written = proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, raw, Int32(size))
        guard written > 176 else { return nil }
        let pathPointer = raw.advanced(by: 176).assumingMemoryBound(to: CChar.self)
        let path = String(cString: pathPointer)
        return path.isEmpty ? nil : path
    }

    private static func socketDetail(pid: Int32, fd: Int32) -> String? {
        var info = socket_fdinfo()
        let capacity = Int32(MemoryLayout<socket_fdinfo>.stride)
        let written = withUnsafeMutablePointer(to: &info) {
            proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, $0, capacity)
        }
        guard written >= Int32(MemoryLayout<socket_info>.size) else { return nil }

        let socket = info.psi
        switch Int(socket.soi_kind) {
        case Int(SOCKINFO_TCP):
            let tcp = socket.soi_proto.pri_tcp
            guard let endpoints = decodeInternetSocket(tcp.tcpsi_ini) else { return nil }
            let state = tcpStateLabel(tcp.tcpsi_state)
            if tcp.tcpsi_state == 1 {
                return "\(endpoints.proto) \(endpoints.local):\(endpoints.localPort) LISTEN"
            }
            let suffix = state.isEmpty ? "" : " [\(state)]"
            return "\(endpoints.proto) \(endpoints.local):\(endpoints.localPort) → \(endpoints.remote):\(endpoints.remotePort)\(suffix)"
        case Int(SOCKINFO_IN):
            guard let endpoints = decodeInternetSocket(socket.soi_proto.pri_in) else { return nil }
            if endpoints.remotePort == 0 || isUnspecifiedAddress(endpoints.remote) {
                return "\(endpoints.proto.replacingOccurrences(of: "TCP", with: "UDP")) \(endpoints.local):\(endpoints.localPort)"
            }
            let proto = endpoints.proto.replacingOccurrences(of: "TCP", with: "UDP")
            return "\(proto) \(endpoints.local):\(endpoints.localPort) → \(endpoints.remote):\(endpoints.remotePort)"
        case Int(SOCKINFO_UN):
            return "Unix socket"
        default:
            return "Socket kind \(socket.soi_kind)"
        }
    }

    private static func decodeInternetSocket(
        _ info: in_sockinfo
    ) -> (proto: String, local: String, localPort: UInt16, remote: String, remotePort: UInt16)? {
        let localPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: info.insi_lport))
        let remotePort = UInt16(bigEndian: UInt16(truncatingIfNeeded: info.insi_fport))
        if info.insi_vflag & UInt8(INI_IPV4) != 0 {
            var localAddress = info.insi_laddr.ina_46.i46a_addr4
            var remoteAddress = info.insi_faddr.ina_46.i46a_addr4
            return (
                "TCP4",
                formatIPv4(&localAddress),
                localPort,
                formatIPv4(&remoteAddress),
                remotePort
            )
        }
        if info.insi_vflag & UInt8(INI_IPV6) != 0 {
            var localAddress = info.insi_laddr.ina_6
            var remoteAddress = info.insi_faddr.ina_6
            return (
                "TCP6",
                formatIPv6(&localAddress),
                localPort,
                formatIPv6(&remoteAddress),
                remotePort
            )
        }
        return nil
    }

    private static func formatIPv4(_ address: inout in_addr) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &address, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func formatIPv6(_ address: inout in6_addr) -> String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &address, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func isUnspecifiedAddress(_ address: String) -> Bool {
        address == "0.0.0.0" || address == "::" || address.isEmpty
    }

    private static func tcpStateLabel(_ state: Int32) -> String {
        switch state {
        case 0: "CLOSED"
        case 1: "LISTEN"
        case 2: "SYN_SENT"
        case 3: "SYN_RECEIVED"
        case 4: "ESTABLISHED"
        case 5: "CLOSE_WAIT"
        case 6: "FIN_WAIT_1"
        case 7: "CLOSING"
        case 8: "LAST_ACK"
        case 9: "FIN_WAIT_2"
        case 10: "TIME_WAIT"
        default: ""
        }
    }

    static func mapErrno(_ code: Int32) -> ProcessInspectionError {
        switch code {
        case EPERM, EACCES:
            return .accessDenied
        case ESRCH:
            return .notFound
        default:
            return .unavailable
        }
    }
}

enum ProcessSampler {
    static func sample(pid: Int32) -> Result<URL, ProcessInspectionError> {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sample-\(pid)-\(Int(Date().timeIntervalSince1970)).txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = ["\(pid)", "1", "-file", url.path]
        let errorPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        do {
            try process.run()
        } catch {
            return .failure(.unavailable)
        }
        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) {
            return .success(url)
        }
        let errorText = String(data: errorData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if errorText?.localizedCaseInsensitiveContains("denied") == true {
            return .failure(.accessDenied)
        }
        return .failure(.unavailable)
    }
}

enum TaskForceQuit {
    static func kill(pid: Int32) -> TaskTerminateResult {
        guard pid > 1 else {
            return .failure("Unable to force quit this task.")
        }
        let ownPID = Int32(ProcessInfo.processInfo.processIdentifier)
        guard pid != ownPID else {
            return .failure("Unable to end Task Manager itself.")
        }
        if Darwin.kill(pid, SIGKILL) == 0 {
            return .success
        }
        let code = errno
        if code == ESRCH {
            return .success
        }
        if code == EPERM {
            return .failure("Permission denied. Unable to force quit this task.")
        }
        return .failure(String(cString: strerror(code)))
    }
}

struct ProcessFilterField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var text: String
    var placeholder: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AppTheme.secondaryText(colorScheme))
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused(focus)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.secondaryText(colorScheme))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(width: 220, height: 22)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(AppTheme.separator(colorScheme), lineWidth: 1)
        )
    }
}

@MainActor
private enum ProcessInspectorFormatters {
    static let started: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static let integer: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()
}

struct ProcessInspectorBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var language
    let row: ProcessRowData
    let parentName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(row.path.isEmpty ? language.text("路径不可用", "Path unavailable") : row.path)
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText(colorScheme))
                .lineLimit(2)
                .textSelection(.enabled)

            HStack(alignment: .top, spacing: 18) {
                inspectorGroup(language.text("标识", "Identity")) {
                    inspectorPair(language.text("父进程", "Parent"), parentName)
                    inspectorPair(language.text("用户", "User"), row.userName.isEmpty ? unavailable : row.userName)
                    inspectorPair(language.text("状态", "Status"), language.localizeProcessStatus(row.status))
                    inspectorPair(language.text("体系结构", "Architecture"), row.platform.isEmpty ? unavailable : language.localizePlatform(row.platform))
                }
                inspectorGroup(language.text("生存期", "Lifetime")) {
                    inspectorPair(language.text("启动时间", "Started"), startedText)
                    inspectorPair(language.text("运行时间", "Uptime"), uptimeText)
                    inspectorPair(language.text("线程", "Threads"), "\(row.threadCount)")
                    inspectorPair(language.text("优先级", "Priority"), priorityText)
                }
                inspectorGroup(language.text("处理器", "Processor")) {
                    inspectorPair("CPU", DisplayFormat.percentWithPrecision(row.cpuPercent, digits: 1))
                    inspectorPair(language.text("CPU 时间", "CPU time"), DisplayFormat.cpuTime(Double(row.cpuTimeNanoseconds) / 1_000_000_000.0))
                    inspectorPair("GPU", unavailable)
                    inspectorPair("NPU", DisplayFormat.memory(row.neuralFootprintBytes))
                }
                inspectorGroup(language.text("内存", "Memory")) {
                    inspectorPair(language.text("占用", "Footprint"), DisplayFormat.memory(row.physFootprintBytes == 0 ? row.memoryBytes : row.physFootprintBytes))
                    inspectorPair(language.text("常驻", "Resident"), DisplayFormat.memory(row.memoryBytes))
                    inspectorPair(language.text("页面错误", "Page faults"), pageFaultsText)
                }
                inspectorGroup(language.text("磁盘", "Disk")) {
                    inspectorPair(language.text("读取", "Reading"), DisplayFormat.throughput(row.diskReadBytesPerSecond))
                    inspectorPair(language.text("写入", "Writing"), DisplayFormat.throughput(row.diskWriteBytesPerSecond))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.tableHeader(colorScheme))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.strongSeparator(colorScheme))
                .frame(height: 1)
        }
    }

    private var unavailable: String {
        language.text("不可用", "Unavailable")
    }

    private var startedText: String {
        guard row.startSeconds > 0 else { return unavailable }
        let date = Date(timeIntervalSince1970: TimeInterval(row.startSeconds))
        return ProcessInspectorFormatters.started.string(from: date)
    }

    private var uptimeText: String {
        guard row.startSeconds > 0 else { return unavailable }
        let seconds = max(0, Date().timeIntervalSince1970 - TimeInterval(row.startSeconds))
        return DisplayFormat.uptime(seconds)
    }

    private var priorityText: String {
        let title = ProcessPriorityPreset.title(forNice: row.nice, language: language)
        return "\(title) (\(row.nice))"
    }

    private var pageFaultsText: String {
        return ProcessInspectorFormatters.integer.string(from: NSNumber(value: row.pageFaults)) ?? "\(row.pageFaults)"
    }

    private func inspectorGroup(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(AppTheme.secondaryText(colorScheme))
            content()
        }
        .frame(minWidth: 120, alignment: .leading)
    }

    private func inspectorPair(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryText(colorScheme))
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.primaryText(colorScheme))
                .lineLimit(1)
        }
    }
}

struct ProcessOpenFilesSheet: View {
    @Environment(\.appLanguage) private var language
    @Environment(\.dismiss) private var dismiss
    let pid: Int32
    let processName: String
    @State private var rows: [ProcessOpenFileRow] = []
    @State private var errorText: String?
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(language.text("打开的文件、套接字", "Open files and sockets"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button(language.text("关闭", "Close")) {
                    dismiss()
                }
            }
            Text("\(processName) (\(pid))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorText {
                Text(errorText)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                Table(rows) {
                    TableColumn("FD") { row in
                        Text("\(row.fd)")
                    }
                    .width(60)
                    TableColumn(language.text("类型", "Type"), value: \.kind)
                        .width(80)
                    TableColumn(language.text("详细信息", "Details"), value: \.detail)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 420)
        .task(id: pid) {
            await loadRows()
        }
    }

    private func loadRows() async {
        isLoading = true
        let pid = self.pid
        let language = self.language
        let result = await Task.detached(priority: .userInitiated) {
            ProcessInspector.openFiles(pid: pid)
        }.value
        switch result {
        case .success(let rows):
            self.rows = rows
            errorText = rows.isEmpty ? language.text("未报告可访问的打开资源。", "No accessible open resources were reported.") : nil
        case .failure(.accessDenied):
            rows = []
            errorText = language.text("访问被拒绝", "Access denied")
        case .failure(.notFound):
            rows = []
            errorText = language.text("该进程已不再运行。", "The process is no longer running.")
        case .failure(.unavailable):
            rows = []
            errorText = language.text("不可用", "Unavailable")
        }
        isLoading = false
    }
}
