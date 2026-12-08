import SwiftUI

private enum ProcessColumnLayout {
    static let pageInsetLeading: CGFloat = 8
    static let pageInsetTrailing: CGFloat = 14
    static let scrollBarReserve: CGFloat = 18
    static let name: CGFloat = 380
    static let cpu: CGFloat = 88
    static let memory: CGFloat = 108
    static let disk: CGFloat = 96
    static let network: CGFloat = 88
    static let power: CGFloat = 126
    static let trend: CGFloat = 138
    static let totalWidth: CGFloat = name + cpu + memory + disk + network + power + trend
    static let rowHeight: CGFloat = 36
    static let headerHeight: CGFloat = 50
}

private enum ProcessColumn {
    case name
    case cpu
    case memory
    case disk
    case network
    case power
    case trend
}

struct ProcessesPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var language
    @ObservedObject var monitor: SystemMonitor
    @Binding var collapsedSections: Set<ProcessSectionKind>
    @Binding var collapsedHelpers: Set<Int32>
    @Binding var selectedPID: Int32?
    var selectedSectionKind: ProcessSectionKind? = nil
    @Binding var memoryDisplayMode: ProcessResourceDisplayMode
    @Binding var diskDisplayMode: ProcessResourceDisplayMode
    @Binding var networkDisplayMode: ProcessResourceDisplayMode
    var filterText: String = ""
    var showsInspector: Bool = true
    var followSelectedProcess: Bool = false
    var processRefreshTick: UInt64 = 0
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
    @Binding var sortKey: ProcessSortKey
    @Binding var ascending: Bool
    @State private var hoveredSortKey: ProcessSortKey?

    var body: some View {
        GeometryReader { proxy in
            let widths = scaledWidths(for: proxy.size.width)

            VStack(alignment: .leading, spacing: 0) {
                processHeaderRow(widths: widths)
                    .frame(width: widths.total, alignment: .leading)

                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visibleSectionRows, id: \.section.id) { item in
                                sectionHeader(item.section, width: widths.total)
                                    .id(item.section.kind.rawValue)

                                ForEach(Array(item.rows.enumerated()), id: \.element.id) { index, visible in
                                    processDataRow(visible, rowIndex: index, widths: widths)
                                        .id(visible.row.pid)
                                }
                            }
                        }
                        .frame(width: widths.total, alignment: .leading)
                        .padding(.bottom, 16)
                    }
                    .onChange(of: selectedPID) { _, newValue in
                        guard let newValue else { return }
                        scrollProxy.scrollTo(newValue)
                    }
                    .onChange(of: selectedSectionKind) { _, newValue in
                        guard let newValue else { return }
                        scrollProxy.scrollTo(newValue.rawValue)
                    }
                    .onChange(of: processRefreshTick) { _, _ in
                        guard followSelectedProcess, let selectedPID else { return }
                        scrollProxy.scrollTo(selectedPID)
                    }
                    .onChange(of: filterText) { _, _ in
                        guard followSelectedProcess, let selectedPID else { return }
                        scrollProxy.scrollTo(selectedPID)
                    }
                }

                if showsInspector, let inspectorRow {
                    ProcessInspectorBar(row: inspectorRow, parentName: parentName(for: inspectorRow))
                }
            }
            .padding(.top, 8)
            .padding(.leading, ProcessColumnLayout.pageInsetLeading)
            .padding(.trailing, ProcessColumnLayout.pageInsetTrailing)
        }
    }

    private var sortedSections: [ProcessSectionData] {
        monitor.processSections.map { section in
            ProcessSectionData(
                kind: section.kind,
                rows: section.rows.sorted(by: compareRows).map { parent in
                    parent.children.isEmpty ? parent : parent.replacingChildren(parent.children.sorted(by: compareRows))
                },
                totalCount: section.totalCount
            )
        }
    }

    private var visibleSectionRows: [(section: ProcessSectionData, rows: [ProcessVisibleRow])] {
        ProcessTablePresentation.visibleRows(
            in: sortedSections,
            collapsedSections: collapsedSections,
            collapsedHelpers: collapsedHelpers,
            filter: filterText
        )
    }

    private var inspectorRow: ProcessRowData? {
        guard let selectedPID else { return nil }
        return monitor.selfProcessRow(pid: selectedPID)
            ?? monitor.flattenedProcessRow(pid: selectedPID)
    }

    private func parentName(for row: ProcessRowData) -> String {
        guard let parentPID = row.parentPID else {
            return language.text("无", "None")
        }
        if let parent = monitor.flattenedProcessRow(pid: parentPID) ?? monitor.selfProcessRow(pid: parentPID) {
            return "\(parent.name) (\(parentPID))"
        }
        return "\(parentPID)"
    }

    private func processHeaderRow(widths: ProcessScaledWidths) -> some View {
        HStack(spacing: 0) {
            tableCellHeader(language.text("名称", "Name"), sortKey: .name, width: widths.width(for: .name), background: AppTheme.tableHeader(colorScheme), align: .leading)
            tableMetricHeader(DisplayFormat.percent(monitor.cpu.utilizationPercent), label: "CPU", sortKey: .cpu, width: widths.width(for: .cpu))
            tableMetricHeader(DisplayFormat.percent(percentMemory), label: language.text("内存", "Memory"), sortKey: .memory, width: widths.width(for: .memory))
            tableMetricHeader(diskBusyLabel, label: language.text("磁盘", "Disk"), sortKey: .disk, width: widths.width(for: .disk))
            tableMetricHeader(networkBusyLabel, label: language.text("网络", "Network"), sortKey: .network, width: widths.width(for: .network))
            tableCellHeader(language.text("电源使用情况", "Power usage"), sortKey: .power, width: widths.width(for: .power), background: AppTheme.tableHeader(colorScheme), align: .leading)
            tableCellHeader(language.text("电源使用情况趋势", "Power trend"), sortKey: .trend, width: widths.width(for: .trend), background: AppTheme.tableHeader(colorScheme), align: .leading)
        }
        .frame(height: ProcessColumnLayout.headerHeight)
        .background(AppTheme.tableHeaderStrong(colorScheme))
        .bottomDivider(AppTheme.strongSeparator(colorScheme))
    }

    private var percentMemory: Double {
        guard monitor.memory.totalBytes > 0 else { return 0 }
        return Double(monitor.memory.usedBytes) / Double(monitor.memory.totalBytes) * 100
    }

    private var diskBusyLabel: String {
        DisplayFormat.percent(monitor.disks.map(\.activityPercent).max() ?? 0)
    }

    private var networkBusyLabel: String {
        let total = monitor.networks.reduce(UInt64(0)) { $0 + $1.sendBytesPerSecond + $1.receiveBytesPerSecond }
        let linkCapacity = monitor.networks.reduce(UInt64(0)) { $0 + $1.linkSpeedBitsPerSecond }
        guard linkCapacity > 0 else { return total == 0 ? "0%" : "--" }
        let percent = min(Double(total) * 8 / Double(linkCapacity) * 100, 100)
        return DisplayFormat.percent(percent)
    }

    private func sectionHeader(_ section: ProcessSectionData, width: CGFloat) -> some View {
        Button {
            toggleSection(section.kind)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsedSections.contains(section.kind) ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                Text(section.title(in: language))
                    .font(.system(size: 15))
            }
            .foregroundStyle(Color(red: 0.16, green: 0.34, blue: 0.77))
            .padding(.top, 12)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .frame(width: width, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selectedSectionKind == section.kind ? AppTheme.selectedRow(colorScheme) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func tableCellHeader(_ title: String, sortKey: ProcessSortKey, width: CGFloat, background: Color, align: Alignment) -> some View {
        Button {
            changeSort(to: sortKey)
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
            .frame(width: width, height: ProcessColumnLayout.headerHeight, alignment: align)
        }
        .buttonStyle(.plain)
        .background(background)
        .onHover { hovering in
            hoveredSortKey = hovering ? sortKey : nil
        }
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func tableMetricHeader(_ value: String, label: String, sortKey: ProcessSortKey, width: CGFloat) -> some View {
        Button {
            changeSort(to: sortKey)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.system(size: 13, weight: .semibold))
                    if self.sortKey == sortKey {
                        Image(systemName: ascending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(width: width, height: ProcessColumnLayout.headerHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(AppTheme.tableMetricHeader(colorScheme))
        .onHover { hovering in
            hoveredSortKey = hovering ? sortKey : nil
        }
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func processDataRow(_ visible: ProcessVisibleRow, rowIndex: Int, widths: ProcessScaledWidths) -> some View {
        let row = visible.row
        return HStack(spacing: 0) {
            rowNameCell(visible, width: widths.width(for: .name))
            rowMetricCell(DisplayFormat.percentWithPrecision(row.cpuPercent, digits: 1), width: widths.width(for: .cpu))
            rowMetricCell(memoryText(for: row), width: widths.width(for: .memory))
            rowMetricCell(diskText(for: row), width: widths.width(for: .disk))
            rowMetricCell(networkText(for: row), width: widths.width(for: .network))
            rowMetricCell(localizedImpactText(row.powerImpact), width: widths.width(for: .power))
            rowMetricCell(localizedImpactText(row.trend), width: widths.width(for: .trend))
        }
        .frame(height: ProcessColumnLayout.rowHeight)
        .background(processRowBackground(row, rowIndex: rowIndex))
        .contentShape(Rectangle())
        .onTapGesture {
            selectedPID = row.pid
        }
        .contextMenu {
            processContextMenu(for: row)
        }
    }

    private func processRowBackground(_ row: ProcessRowData, rowIndex: Int) -> Color {
        if selectedPID == row.pid {
            return AppTheme.selectedRow(colorScheme)
        }
        return rowIndex.isMultiple(of: 2) ? AppTheme.rowEven(colorScheme) : AppTheme.rowOdd(colorScheme)
    }

    private func rowNameCell(_ visible: ProcessVisibleRow, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            if visible.isChild {
                Color.clear.frame(width: 18, height: 12)
                Color.clear.frame(width: 12, height: 12)
            } else if visible.row.isParent {
                Button {
                    toggleHelpers(for: visible.row.pid)
                } label: {
                    Image(systemName: helpersExpanded(visible.row.pid) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryText(colorScheme))
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 12, height: 12)
            }
            ProcessIconView(icon: visible.row.icon, path: visible.row.path)
            Text(visible.row.name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer()
        }
        .padding(.leading, visible.isChild ? 22 : 10)
        .frame(width: width, height: ProcessColumnLayout.rowHeight, alignment: .leading)
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func localizedImpactText(_ value: String) -> String {
        language.localizeImpact(value)
    }

    private func rowMetricCell(_ value: String, width: CGFloat) -> some View {
        Text(value)
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.leading, 8)
            .frame(width: width, height: ProcessColumnLayout.rowHeight, alignment: .leading)
            .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func changeSort(to key: ProcessSortKey) {
        if sortKey == key {
            ascending.toggle()
        } else {
            sortKey = key
            ascending = (key == .name || key == .power || key == .trend)
        }
    }

    private func toggleSection(_ kind: ProcessSectionKind) {
        if collapsedSections.contains(kind) {
            collapsedSections.remove(kind)
        } else {
            collapsedSections.insert(kind)
        }
    }

    private func toggleHelpers(for pid: Int32) {
        if collapsedHelpers.contains(pid) {
            collapsedHelpers.remove(pid)
        } else {
            collapsedHelpers.insert(pid)
        }
    }

    private func helpersExpanded(_ pid: Int32) -> Bool {
        let filtering = !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return filtering || !collapsedHelpers.contains(pid)
    }

    private func scaledWidths(for availableWidth: CGFloat) -> ProcessScaledWidths {
        let usableWidth = max(
            720,
            availableWidth - ProcessColumnLayout.pageInsetLeading - ProcessColumnLayout.pageInsetTrailing - ProcessColumnLayout.scrollBarReserve
        )
        let scale = usableWidth / ProcessColumnLayout.totalWidth
        return ProcessScaledWidths(scale: scale)
    }

    private func compareRows(_ lhs: ProcessRowData, _ rhs: ProcessRowData) -> Bool {
        lhs.isOrdered(before: rhs, sortKey: sortKey, ascending: ascending)
    }

    private func processContextMenu(for row: ProcessRowData) -> some View {
        Group {
            if shouldShowRestartInsteadOfTerminate(row) {
                Button(language.text("重新启动", "Restart")) {
                    selectedPID = row.pid
                    onRestartTask(row)
                }
            } else if canTerminate(row) {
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
            } else if canRestart(row) {
                Button(language.text("重新启动", "Restart")) {
                    selectedPID = row.pid
                    onRestartTask(row)
                }
            }

            Menu(language.text("资源值", "Resource values")) {
                Menu(language.text("内存", "Memory")) {
                    resourceValueButton(language.text("百分比", "Percent"), selected: memoryDisplayMode == .percent) {
                        memoryDisplayMode = .percent
                    }
                    resourceValueButton(language.text("值", "Values"), selected: memoryDisplayMode == .value) {
                        memoryDisplayMode = .value
                    }
                }
                Menu(language.text("磁盘", "Disk")) {
                    resourceValueButton(language.text("百分比", "Percent"), selected: diskDisplayMode == .percent) {
                        diskDisplayMode = .percent
                    }
                    resourceValueButton(language.text("值", "Values"), selected: diskDisplayMode == .value) {
                        diskDisplayMode = .value
                    }
                }
                Menu(language.text("网络", "Network")) {
                    resourceValueButton(language.text("百分比", "Percent"), selected: networkDisplayMode == .percent) {
                        networkDisplayMode = .percent
                    }
                    resourceValueButton(language.text("值", "Values"), selected: networkDisplayMode == .value) {
                        networkDisplayMode = .value
                    }
                }
            }

            Button(language.text("转到详细信息", "Go to details")) {
                selectedPID = row.pid
                onOpenDetailsTab(row.pid)
            }

            Button(language.text("打开文件所在的位置", "Open file location")) {
                onRevealInFinder(row.path)
            }
            .disabled(row.path.isEmpty)

            Button(language.text("检查打开的文件…", "Inspect open files…")) {
                selectedPID = row.pid
                onInspectOpenFiles(row)
            }

            Button(language.text("创建进程采样", "Create process sample")) {
                selectedPID = row.pid
                onCreateSample(row)
            }

            Button(language.text("在线搜索", "Search online")) {
                onSearchWeb(row.name)
            }

            Button(language.text("属性", "Properties")) {
                onShowProperties(row)
            }

            Divider()

            Button(language.text("复制", "Copy")) {
                onCopyProcessDetails(row)
            }
            Button(language.text("复制路径", "Copy path")) {
                onCopyPath(row)
            }
            .disabled(row.path.isEmpty)
            Button(language.text("复制命令行", "Copy command line")) {
                onCopyCommandLine(row)
            }
        }
    }

    @ViewBuilder
    private func resourceValueButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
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

    private func memoryText(for row: ProcessRowData) -> String {
        switch memoryDisplayMode {
        case .value:
            return DisplayFormat.memory(row.memoryBytes)
        case .percent:
            guard monitor.memory.totalBytes > 0 else { return "0%" }
            let percent = Double(row.memoryBytes) / Double(monitor.memory.totalBytes) * 100
            return DisplayFormat.percentWithPrecision(percent, digits: 1)
        }
    }

    private func diskText(for row: ProcessRowData) -> String {
        switch diskDisplayMode {
        case .value:
            return DisplayFormat.throughput(row.diskBytesPerSecond)
        case .percent:
            let ceiling = max(monitor.disks.map(\.transferChartCeilingBytesPerSecond).max() ?? 0, 4 * 1024 * 1024)
            let percent = min(Double(row.diskBytesPerSecond) / Double(ceiling) * 100, 100)
            return DisplayFormat.percentWithPrecision(percent, digits: 0)
        }
    }

    private func networkText(for row: ProcessRowData) -> String {
        switch networkDisplayMode {
        case .value:
            return row.networkText
        case .percent:
            let total = monitor.networks.reduce(UInt64(0)) { $0 + $1.sendBytesPerSecond + $1.receiveBytesPerSecond }
            guard total > 0 else { return "0%" }
            let percent = min(Double(row.networkBytesPerSecond) / Double(total) * 100, 100)
            return DisplayFormat.percentWithPrecision(percent, digits: 0)
        }
    }
}

struct ProcessScaledWidths {
    let name: CGFloat
    let cpu: CGFloat
    let memory: CGFloat
    let disk: CGFloat
    let network: CGFloat
    let power: CGFloat
    let trend: CGFloat

    init(scale: CGFloat) {
        name = ProcessColumnLayout.name * scale
        cpu = ProcessColumnLayout.cpu * scale
        memory = ProcessColumnLayout.memory * scale
        disk = ProcessColumnLayout.disk * scale
        network = ProcessColumnLayout.network * scale
        power = ProcessColumnLayout.power * scale
        trend = ProcessColumnLayout.trend * scale
    }

    fileprivate func width(for column: ProcessColumn) -> CGFloat {
        switch column {
        case .name: name
        case .cpu: cpu
        case .memory: memory
        case .disk: disk
        case .network: network
        case .power: power
        case .trend: trend
        }
    }

    var total: CGFloat { name + cpu + memory + disk + network + power + trend }
}

@MainActor
private final class ProcessIconCache {
    static let shared = ProcessIconCache()

    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 256
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func icon(for path: String) -> NSImage? {
        guard let resolvedPath = resolvedIconPath(from: path) else { return nil }
        let key = resolvedPath as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let source = NSWorkspace.shared.icon(forFile: resolvedPath)
        let targetSize = NSSize(width: 16, height: 16)
        let thumbnail = NSImage(size: targetSize)
        thumbnail.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(
            in: NSRect(origin: .zero, size: targetSize),
            from: NSRect(origin: .zero, size: source.size),
            operation: .copy,
            fraction: 1
        )
        thumbnail.unlockFocus()
        cache.setObject(thumbnail, forKey: key, cost: 16 * 16 * 4 * 4)
        return thumbnail
    }

    private func resolvedIconPath(from path: String) -> String? {
        guard !path.isEmpty else { return nil }
        if path.hasSuffix(".app") { return path }
        let nsPath = path as NSString
        let range = nsPath.range(of: ".app/")
        if range.location != NSNotFound, let swiftRange = Range(range, in: path) {
            return String(path[..<swiftRange.upperBound].dropLast())
        }
        return path
    }
}

struct ProcessIconView: View {
    let icon: NSImage?
    var path: String = ""

    var body: some View {
        if let resolved = icon ?? ProcessIconCache.shared.icon(for: path) {
            Image(nsImage: resolved)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color.gray.opacity(0.26))
                .frame(width: 16, height: 16)
                .overlay(Image(systemName: "app").font(.system(size: 8)).foregroundStyle(.secondary))
        }
    }
}
