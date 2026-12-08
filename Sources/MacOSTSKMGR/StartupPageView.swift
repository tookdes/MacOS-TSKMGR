import SwiftUI
import Darwin

private enum StartupColumnLayout {
    static let insetLeading: CGFloat = 8
    static let insetTrailing: CGFloat = 14
    static let scrollBarReserve: CGFloat = 18
    static let name: CGFloat = 280
    static let publisher: CGFloat = 210
    static let status: CGFloat = 120
    static let impact: CGFloat = 110
    static let totalWidth: CGFloat = name + publisher + status + impact
    static let rowHeight: CGFloat = 34
    static let headerHeight: CGFloat = 44
}

private enum StartupSortKey {
    case name
    case publisher
    case status
    case impact
}

struct StartupPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appLanguage) private var language
    @ObservedObject var monitor: SystemMonitor
    @State private var sortKey: StartupSortKey = .name
    @State private var ascending = true
    @State private var selectedRowID: String?
    @State private var sortedRowsCache: [StartupItemRowData] = []
    @State private var actionErrorMessage = ""

    var body: some View {
        GeometryReader { proxy in
            let widths = scaledWidths(for: proxy.size.width)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    Text(language.text("本次会话运行时间: ", "Session uptime: ") + DisplayFormat.uptime(monitor.currentBootSeconds()))
                        .font(.system(size: 14))
                        .foregroundStyle(AppTheme.primaryText(colorScheme))
                }
                .frame(width: widths.total, alignment: .trailing)
                .padding(.bottom, 10)

                HStack(spacing: 0) {
                    headerCell(language.text("名称", "Name"), sortKey: .name, width: widths.name)
                    headerCell(language.text("发布者", "Publisher"), sortKey: .publisher, width: widths.publisher)
                    headerCell(language.text("状态", "Status"), sortKey: .status, width: widths.status)
                    headerCell(language.text("启动影响", "Impact"), sortKey: .impact, width: widths.impact)
                }
                .frame(width: widths.total, height: StartupColumnLayout.headerHeight, alignment: .leading)
                .background(AppTheme.tableHeader(colorScheme))
                .bottomDivider(AppTheme.strongSeparator(colorScheme))

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(sortedRowsCache.enumerated()), id: \.element.id) { index, row in
                            HStack(spacing: 0) {
                                nameRowCell(row, width: widths.name)
                                rowCell(language.localizeDirectoryLabel(row.publisher), width: widths.publisher, align: .leading)
                                rowCell(statusText(for: row), width: widths.status, align: .leading)
                                rowCell(language.localizeStartupImpact(row.startupImpact), width: widths.impact, align: .leading)
                            }
                            .frame(height: StartupColumnLayout.rowHeight)
                            .background(startupRowBackground(row, rowIndex: index))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedRowID = row.id
                            }
                            .contextMenu {
                                Button(toggleMenuTitle(for: row)) {
                                    toggleStartupItem(row)
                                }
                                .disabled(!canToggleStartupItem(row))

                                Button(language.text("打开文件所在的位置", "Open file location")) {
                                    revealStartupItem(row)
                                }
                                .disabled(!canRevealStartupItem(row))

                                Button(language.text("在线搜索", "Search online")) {
                                    searchStartupItem(row)
                                }

                                Button(language.text("属性", "Properties")) {
                                    showStartupItemProperties(row)
                                }
                                .disabled(!canShowStartupItemProperties(row))
                            }
                        }
                    }
                    .frame(width: widths.total, alignment: .leading)
                    .padding(.bottom, 16)
                }
            }
            .padding(.top, 18)
            .padding(.leading, StartupColumnLayout.insetLeading)
            .padding(.trailing, StartupColumnLayout.insetTrailing)
            .onAppear(perform: updateSortedRows)
            .onChange(of: startupRowsSignature) { _, _ in updateSortedRows() }
            .onChange(of: sortKey) { _, _ in updateSortedRows() }
            .onChange(of: ascending) { _, _ in updateSortedRows() }
        }
        .alert(
            language.text("启动项操作失败", "Startup item action failed"),
            isPresented: Binding(
                get: { !actionErrorMessage.isEmpty },
                set: { if !$0 { actionErrorMessage = "" } }
            )
        ) {
            Button(language.text("确定", "OK"), role: .cancel) {
                actionErrorMessage = ""
            }
        } message: {
            Text(actionErrorMessage)
        }
    }

    private var startupRowsSignature: [String] {
        monitor.startupRows.map { "\($0.id)|\($0.name)|\($0.status)|\($0.publisher)|\($0.startupImpact)" }
    }

    private func updateSortedRows() {
        sortedRowsCache = monitor.startupRows.sorted { lhs, rhs in
            let ordered: Bool?
            switch sortKey {
            case .name:
                ordered = StableSort.compareNames(lhs.name, rhs.name, ascending: ascending)
            case .publisher:
                ordered = StableSort.compareNames(lhs.publisher, rhs.publisher, ascending: ascending)
            case .status:
                ordered = StableSort.compareNames(lhs.status, rhs.status, ascending: ascending)
            case .impact:
                ordered = StableSort.compareNames(lhs.startupImpact, rhs.startupImpact, ascending: ascending)
            }
            if let ordered {
                return ordered
            }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    private func headerCell(_ title: String, sortKey: StartupSortKey, width: CGFloat) -> some View {
        Button {
            if self.sortKey == sortKey {
                ascending.toggle()
            } else {
                self.sortKey = sortKey
                ascending = true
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
            .frame(width: width, height: StartupColumnLayout.headerHeight, alignment: .leading)
        }
        .buttonStyle(.plain)
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func rowCell(_ value: String, width: CGFloat, align: Alignment) -> some View {
        Text(value)
            .font(.system(size: 13))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(width: width, height: StartupColumnLayout.rowHeight, alignment: align)
            .foregroundStyle(AppTheme.primaryText(colorScheme))
            .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func nameRowCell(_ row: StartupItemRowData, width: CGFloat) -> some View {
        HStack(spacing: 8) {
            ProcessIconView(icon: row.icon)
            Text(row.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .foregroundStyle(AppTheme.primaryText(colorScheme))
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: StartupColumnLayout.rowHeight, alignment: .leading)
        .trailingDivider(AppTheme.separator(colorScheme))
    }

    private func startupRowBackground(_ row: StartupItemRowData, rowIndex: Int) -> Color {
        if selectedRowID == row.id {
            return AppTheme.selectedRow(colorScheme)
        }
        return rowIndex.isMultiple(of: 2) ? AppTheme.rowEven(colorScheme) : AppTheme.rowOdd(colorScheme)
    }

    private func statusText(for row: StartupItemRowData) -> String {
        let raw = isDisabled(row) ? language.text("已禁用", "Disabled") : row.status
        return language.localizeStartupStatus(raw)
    }

    private func isDisabled(_ row: StartupItemRowData) -> Bool {
        row.status == "Disabled"
    }

    private func toggleMenuTitle(for row: StartupItemRowData) -> String {
        isDisabled(row) ? language.text("启用", "Enable") : language.text("禁用", "Disable")
    }

    private func canToggleStartupItem(_ row: StartupItemRowData) -> Bool {
        guard row.id.hasPrefix("/") else { return false }
        if row.id.hasPrefix("/System/Library/") {
            return false
        }
        guard let label = startupLabel(forPlistAt: row.id), SafePrivilegedActions.isTrustedLaunchdLabel(label) else {
            return false
        }
        if SafePrivilegedActions.isTrustedSystemLaunchDaemonPlist(row.id) {
            return true
        }
        let userAgents = ("~/Library/LaunchAgents" as NSString).expandingTildeInPath
        return row.id.hasPrefix("/Library/LaunchAgents/") || row.id.hasPrefix(userAgents + "/")
    }

    private func canRevealStartupItem(_ row: StartupItemRowData) -> Bool {
        row.id.hasPrefix("/")
    }

    private func canShowStartupItemProperties(_ row: StartupItemRowData) -> Bool {
        row.id.hasPrefix("/")
    }

    private func toggleStartupItem(_ row: StartupItemRowData) {
        guard canToggleStartupItem(row) else { return }
        let path = row.id
        let label = startupLabel(forPlistAt: path) ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let group = startupGroup(for: path)
        let enable = isDisabled(row)

        Task {
            let succeeded = await Task.detached(priority: .userInitiated) {
                if group == "system" {
                    return SafePrivilegedActions.toggleSystemLaunchDaemon(path: path, label: label, enable: enable)
                }
                if SafePrivilegedActions.isTrustedGlobalLaunchAgentPlist(path) {
                    return SafePrivilegedActions.toggleGlobalLaunchAgent(path: path, label: label, enable: enable)
                }
                return Self.toggleUserStartupItem(path: path, label: label, enable: enable)
            }.value
            if succeeded {
                monitor.refreshNow()
            } else {
                actionErrorMessage = language.text(
                    "无法修改该启动项。请确认管理员授权并重试。",
                    "Unable to modify this startup item. Authorize administrator access and try again."
                )
            }
        }
    }

    private func startupLabel(forPlistAt path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return nil }
        return plist["Label"] as? String
    }

    private func startupGroup(for path: String) -> String {
        if SafePrivilegedActions.isTrustedSystemLaunchDaemonPlist(path) {
            return "system"
        }
        return "gui/\(getuid())"
    }

    private nonisolated static func toggleUserStartupItem(path: String, label: String, enable: Bool) -> Bool {
        let userAgents = ("~/Library/LaunchAgents" as NSString).expandingTildeInPath + "/"
        guard path.hasPrefix(userAgents) else { return false }
        let domain = "gui/\(getuid())/\(label)"
        let command = enable ? ["enable", domain] : ["disable", domain]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = command
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        guard process.terminationStatus == 0 else { return false }
        return setDisabledFlagInPlist(path: path, disabled: !enable)
    }

    private nonisolated static func setDisabledFlagInPlist(path: String, disabled: Bool) -> Bool {
        guard let data = FileManager.default.contents(atPath: path),
              var plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return false }
        plist["Disabled"] = disabled
        guard let updated = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else {
            return false
        }
        do {
            try updated.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func revealStartupItem(_ row: StartupItemRowData) {
        guard canRevealStartupItem(row) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
    }

    private func searchStartupItem(_ row: StartupItemRowData) {
        let encoded = row.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? row.name
        if let url = URL(string: "https://www.google.com/search?q=\(encoded)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showStartupItemProperties(_ row: StartupItemRowData) {
        guard canShowStartupItemProperties(row) else { return }
        let targetPath = row.id.hasPrefix("/") ? row.id : row.name
        SafePrivilegedActions.openFinderGetInfo(at: targetPath)
    }

    private func scaledWidths(for availableWidth: CGFloat) -> StartupScaledWidths {
        let usableWidth = max(
            720,
            availableWidth - StartupColumnLayout.insetLeading - StartupColumnLayout.insetTrailing - StartupColumnLayout.scrollBarReserve
        )
        let scale = usableWidth / StartupColumnLayout.totalWidth
        return StartupScaledWidths(scale: scale)
    }
}

private struct StartupScaledWidths {
    let name: CGFloat
    let publisher: CGFloat
    let status: CGFloat
    let impact: CGFloat

    init(scale: CGFloat) {
        name = StartupColumnLayout.name * scale
        publisher = StartupColumnLayout.publisher * scale
        status = StartupColumnLayout.status * scale
        impact = StartupColumnLayout.impact * scale
    }

    var total: CGFloat { name + publisher + status + impact }
}
