import SwiftUI

private enum DetailsColumnLayout {
    static let insetLeading: CGFloat = 8
    static let insetTrailing: CGFloat = 14
    static let scrollBarReserve: CGFloat = 18
    static let name: CGFloat = 220
    static let pid: CGFloat = 70
    static let status: CGFloat = 120
    static let user: CGFloat = 120
    static let cpu: CGFloat = 70
    static let memory: CGFloat = 96
    static let neural: CGFloat = 88
    static let ipc: CGFloat = 56
    static let platform: CGFloat = 90
    static let totalWidth: CGFloat = name + pid + status + user + cpu + memory + neural + ipc + platform
    static let rowHeight: CGFloat = 34
    static let headerHeight: CGFloat = 44
}

private enum DetailsSortKey {
    case name
    case pid
    case status
    case user
    case cpu
    case memory
    case neural
    case ipc
    case platform
}

struct DetailsPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var language
    @ObservedObject var monitor: SystemMonitor
    @Binding var selectedPID: Int32?
    @Binding var memoryDisplayMode: ProcessResourceDisplayMode
    let onEndTask: (Int32) -> Void
    let onEndProcessTree: (Int32) -> Void
    let onForceQuit: (Int32) -> Void
    let onRestartTask: (ProcessRowData) -> Void
    let onRevealInFinder: (String) -> Void
    let onSearchWeb: (String) -> Void
    let onShowProperties: (ProcessRowData) -> Void
    let onCopyProcessDetails: (ProcessRowData) -> Void
    let onCopyPath: (ProcessRowData) -> Void
    let onCopyCommandLine: (ProcessRowData) -> Void
    let onInspectOpenFiles: (ProcessRowData) -> Void
    let onCreateSample: (ProcessRowData) -> Void
    let onOpenDetailsTab: (Int32) -> Void
    let onOpenServicesTab: () -> Void
    let onSetPriority: (Int32, ProcessPriorityPreset) -> Void
    var filterText: String = ""
    @State private var sortKey: DetailsSortKey = .memory
    @State private var ascending = false
    @State private var sortedRowsCache: [DetailProcessRowData] = []

    var body: some View {
        GeometryReader { proxy in
            let widths = scaledWidths(for: proxy.size.width)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    headerCell(language.text("名称", "Name"), sortKey: .name, width: widths.name)
                    headerCell("PID", sortKey: .pid, width: widths.pid)
                    headerCell(language.text("状态", "Status"), sortKey: .status, width: widths.status)
                    headerCell(language.text("用户名", "User name"), sortKey: .user, width: widths.user)
                    headerCell("CPU", sortKey: .cpu, width: widths.cpu)
                    headerCell(language.text("内存(活动...)", "Memory (act...)"), sortKey: .memory, width: widths.memory)
                    headerCell(language.text("神经内存", "Neural"), sortKey: .neural, width: widths.neural)
                    headerCell("IPC", sortKey: .ipc, width: widths.ipc)
                    headerCell(language.text("平台", "Platform"), sortKey: .platform, width: widths.platform)
                }
                .frame(width: widths.total, height: DetailsColumnLayout.headerHeight, alignment: .leading)
                .background(AppTheme.tableHeader(colorScheme))
                .bottomDivider(AppTheme.strongSeparator(colorScheme))

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(sortedRowsCache.enumerated()), id: \.element.id) { index, row in
                            HStack(spacing: 0) {
                                nameRowCell(row, width: widths.name)
                                rowCell("\(row.pid)", width: widths.pid)
                                rowCell(language.localizeProcessStatus(row.status), width: widths.status)
                                rowCell(row.userName, width: widths.user)
                                rowCell(DisplayFormat.percentWithPrecision(row.cpuPercent, digits: 1), width: widths.cpu)
                                rowCell(memoryText(for: row), width: widths.memory)
                                rowCell(DisplayFormat.memory(row.neuralFootprintBytes), width: widths.neural)
                                rowCell(DisplayFormat.ipc(row.ipc), width: widths.ipc)
                                rowCell(language.localizePlatform(row.platform), width: widths.platform)
                            }
                            .frame(height: DetailsColumnLayout.rowHeight)
                            .background(detailsRowBackground(row, rowIndex: index))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedPID = row.pid
                            }
                            .contextMenu {
                                detailsContextMenu(for: row)
                            }
                        }
                    }
                    .frame(width: widths.total, alignment: .leading)
                    .padding(.bottom, 16)
                }
            }
            .padding(.top, 18)
            .padding(.leading, DetailsColumnLayout.insetLeading)
            .padding(.trailing, DetailsColumnLayout.insetTrailing)
            .onAppear(perform: updateSortedRows)
            .onChange(of: monitor.processRefreshTick) { _, _ in updateSortedRows() }
            .onChange(of: sortKey) { _, _ in updateSortedRows() }
            .onChange(of: ascending) { _, _ in updateSortedRows() }
            .onChange(of: filterText) { _, _ in updateSortedRows() }
        }
    }

    private func updateSortedRows() {
        let filtered = monitor.detailProcessRows.filter { row in
            ProcessTablePresentation.matches(name: row.name, userName: row.userName, pid: row.pid, query: filterText)
        }
        sortedRowsCache = filtered.sorted { lhs, rhs in
            let ordered: Bool?
            switch sortKey {
            case .name:
                ordered = StableSort.compareNames(lhs.name, rhs.name, ascending: ascending)
            case .pid:
                ordered = StableSort.compare(lhs.pid, rhs.pid, ascending: ascending)
            case .status:
                ordered = StableSort.compareNames(lhs.status, rhs.status, ascending: ascending)
            case .user:
                ordered = StableSort.compareNames(lhs.userName, rhs.userName, ascending: ascending)
            case .cpu:
                ordered = StableSort.compare(lhs.cpuPercent, rhs.cpuPercent, ascending: ascending)
            case .memory:
                ordered = StableSort.compare(lhs.memoryBytes, rhs.memoryBytes, ascending: ascending)
            case .neural:
                ordered = StableSort.compare(lhs.neuralFootprintBytes, rhs.neuralFootprintBytes, ascending: ascending)
            case .ipc:
                ordered = StableSort.compare(lhs.ipc, rhs.ipc, ascending: ascending)
            case .platform:
                ordered = StableSort.compareNames(lhs.platform, rhs.platform, ascending: ascending)
            }
            if let ordered {
                return ordered
            }
            if lhs.pid != rhs.pid {
                return lhs.pid < rhs.pid
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func headerCell(_ title: String, sortKey: DetailsSortKey, width: CGFloat) -> some View {
        Button {
            if self.sortKey == sortKey {
                ascending.toggle()
            } else {
                self.sortKey = sortKey
                ascending = (sortKey == .name || sortKey == .status || sortKey == .user || sortKey == .platform)
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                if self.sortKey == sortKey {
                    Image(systemName: ascending ? "arrow.up" : "arrow.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(width: width, height: DetailsColumnLayout.headerHeight, alignment: .leading)
        }
        .buttonStyle(.plain)
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func nameRowCell(_ row: DetailProcessRowData, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            ProcessIconView(icon: row.icon, path: row.path)
            Text(row.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .foregroundStyle(AppTheme.primaryText(colorScheme))
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: DetailsColumnLayout.rowHeight, alignment: .leading)
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func rowCell(_ value: String, width: CGFloat) -> some View {
        Text(value)
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(width: width, height: DetailsColumnLayout.rowHeight, alignment: .leading)
            .foregroundStyle(AppTheme.primaryText(colorScheme))
            .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func detailsRowBackground(_ row: DetailProcessRowData, rowIndex: Int) -> Color {
        if selectedPID == row.pid {
            return AppTheme.selectedRow(colorScheme)
        }
        return rowIndex.isMultiple(of: 2) ? AppTheme.rowEven(colorScheme) : AppTheme.rowOdd(colorScheme)
    }

    private func scaledWidths(for availableWidth: CGFloat) -> DetailsScaledWidths {
        let usableWidth = max(
            900,
            availableWidth - DetailsColumnLayout.insetLeading - DetailsColumnLayout.insetTrailing - DetailsColumnLayout.scrollBarReserve
        )
        let scale = usableWidth / DetailsColumnLayout.totalWidth
        return DetailsScaledWidths(scale: scale)
    }

    private func detailsContextMenu(for row: DetailProcessRowData) -> some View {
        let processRow = toProcessRow(row)
        return Group {
            if shouldShowRestartInsteadOfTerminate(processRow) {
                Button(language.text("重新启动", "Restart")) {
                    selectedPID = row.pid
                    onRestartTask(processRow)
                }
            } else if canTerminate(processRow) {
                Button(language.text("结束任务", "End task")) {
                    selectedPID = row.pid
                    onEndTask(row.pid)
                }
                Button(language.text("结束进程树", "End process tree")) {
                    selectedPID = row.pid
                    onEndProcessTree(row.pid)
                }
                Button(language.text("强制退出", "Force quit")) {
                    selectedPID = row.pid
                    onForceQuit(row.pid)
                }
            } else if canRestart(processRow) {
                Button(language.text("重新启动", "Restart")) {
                    selectedPID = row.pid
                    onRestartTask(processRow)
                }
            }

            Menu(language.text("设置优先级", "Set priority")) {
                ForEach(ProcessPriorityPreset.allCases, id: \.niceValue) { preset in
                    Button(preset.title(in: language)) {
                        onSetPriority(row.pid, preset)
                    }
                }
            }

            Button(language.text("打开文件所在的位置", "Open file location")) {
                onRevealInFinder(processRow.path)
            }
            .disabled(processRow.path.isEmpty)

            Button(language.text("检查打开的文件…", "Inspect open files…")) {
                selectedPID = row.pid
                onInspectOpenFiles(processRow)
            }

            Button(language.text("创建进程采样", "Create process sample")) {
                selectedPID = row.pid
                onCreateSample(processRow)
            }

            Button(language.text("在线搜索", "Search online")) {
                onSearchWeb(row.name)
            }

            Button(language.text("属性", "Properties")) {
                onShowProperties(processRow)
            }

            Button(language.text("转到服务", "Go to service")) {
                onOpenServicesTab()
            }

            Divider()

            Button(language.text("复制", "Copy")) {
                onCopyProcessDetails(processRow)
            }
            Button(language.text("复制路径", "Copy path")) {
                onCopyPath(processRow)
            }
            .disabled(processRow.path.isEmpty)
            Button(language.text("复制命令行", "Copy command line")) {
                onCopyCommandLine(processRow)
            }
        }
    }

    private func toProcessRow(_ row: DetailProcessRowData) -> ProcessRowData {
        if let existing = monitor.selfProcessRow(pid: row.pid) {
            return existing
        }
        let path = row.path.isEmpty ? monitor.pidPath(pid: row.pid) : row.path
        return ProcessRowData(
            pid: row.pid,
            name: row.name,
            icon: row.icon,
            path: path,
            isApp: path.hasSuffix(".app") || path.contains("/Applications/") || path.contains("/System/Applications/"),
            isParent: false,
            parentPID: nil,
            childCount: 0,
            cpuPercent: row.cpuPercent,
            memoryBytes: row.memoryBytes,
            diskBytesPerSecond: 0,
            networkBytesPerSecond: 0,
            networkText: "0 Mbps",
            powerUsageWatts: 0,
            powerTrendWatts: 0,
            powerImpact: "",
            trend: "",
            threadCount: 0,
            openFiles: 0,
            neuralFootprintBytes: row.neuralFootprintBytes,
            ipc: row.ipc,
            pCoreCPUFraction: 0
        )
    }

    private func canTerminate(_ row: ProcessRowData) -> Bool {
        row.pid > 1 && row.pid != Int32(ProcessInfo.processInfo.processIdentifier)
    }

    private func canRestart(_ row: ProcessRowData) -> Bool {
        !canTerminate(row) && row.isApp && !row.path.isEmpty
    }

    private func shouldShowRestartInsteadOfTerminate(_ row: ProcessRowData) -> Bool {
        let lowerName = row.name.lowercased()
        let lowerPath = row.path.lowercased()
        return lowerName == "finder" || lowerName == "访达" || lowerPath.contains("/system/library/coreservices/finder.app")
    }

    private func memoryText(for row: DetailProcessRowData) -> String {
        switch memoryDisplayMode {
        case .value:
            return DisplayFormat.memory(row.memoryBytes)
        case .percent:
            guard monitor.memory.totalBytes > 0 else { return "0%" }
            let percent = Double(row.memoryBytes) / Double(monitor.memory.totalBytes) * 100
            return DisplayFormat.percentWithPrecision(percent, digits: 1)
        }
    }
}

private struct DetailsScaledWidths {
    let name: CGFloat
    let pid: CGFloat
    let status: CGFloat
    let user: CGFloat
    let cpu: CGFloat
    let memory: CGFloat
    let neural: CGFloat
    let ipc: CGFloat
    let platform: CGFloat

    init(scale: CGFloat) {
        name = DetailsColumnLayout.name * scale
        pid = DetailsColumnLayout.pid * scale
        status = DetailsColumnLayout.status * scale
        user = DetailsColumnLayout.user * scale
        cpu = DetailsColumnLayout.cpu * scale
        memory = DetailsColumnLayout.memory * scale
        neural = DetailsColumnLayout.neural * scale
        ipc = DetailsColumnLayout.ipc * scale
        platform = DetailsColumnLayout.platform * scale
    }

    var total: CGFloat { name + pid + status + user + cpu + memory + neural + ipc + platform }
}
