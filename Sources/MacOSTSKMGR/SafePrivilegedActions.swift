import Foundation
import Darwin

/// Privilege and Finder actions that pass untrusted strings as osascript argv,
/// never by interpolating them into AppleScript or a shell command line.
enum SafePrivilegedActions {
    private static let osascriptPath = "/usr/bin/osascript"
    private static let systemLaunchDaemonsDirectory = "/Library/LaunchDaemons"
    private static let globalLaunchAgentsDirectory = "/Library/LaunchAgents"

    private static let finderGetInfoScript = """
    on run argv
        if (count of argv) < 1 then error "missing path"
        tell application "Finder"
            activate
            set targetItem to POSIX file (item 1 of argv) as alias
            open information window of targetItem
        end tell
    end run
    """

    private static let privilegedZshScript = """
    on run argv
        if (count of argv) < 1 then error "missing command"
        do shell script "/bin/zsh -c " & quoted form of (item 1 of argv) with administrator privileges
    end run
    """

    private static let toggleSystemLaunchDaemonScript = """
    on run argv
        if (count of argv) < 4 then error "missing arguments"
        set theAction to item 1 of argv
        set theLabel to item 2 of argv
        set thePath to item 3 of argv
        set theBool to item 4 of argv
        if theAction is not in {"enable", "disable"} then error "invalid action"
        if theBool is not in {"true", "false"} then error "invalid flag"
        do shell script "/bin/launchctl " & theAction & " " & quoted form of ("system/" & theLabel) & " && /usr/bin/plutil -replace Disabled -bool " & theBool & " " & quoted form of thePath with administrator privileges
    end run
    """

    private static let privilegedLaunchctlScript = """
    on run argv
        if (count of argv) < 1 then error "missing launchctl arguments"
        set commandText to "/bin/launchctl"
        repeat with arg in argv
            set commandText to commandText & " " & quoted form of (contents of arg)
        end repeat
        do shell script commandText with administrator privileges
    end run
    """

    private static let toggleGlobalLaunchAgentScript = """
    on run argv
        if (count of argv) < 5 then error "missing arguments"
        set theAction to item 1 of argv
        set theTarget to item 2 of argv
        set thePath to item 3 of argv
        set theBool to item 4 of argv
        set theUID to item 5 of argv
        if theAction is not in {"enable", "disable"} then error "invalid action"
        if theBool is not in {"true", "false"} then error "invalid flag"
        set launchTarget to "gui/" & theUID & "/" & theTarget
        do shell script "/bin/launchctl " & theAction & " " & quoted form of launchTarget & " && /usr/bin/plutil -replace Disabled -bool " & theBool & " " & quoted form of thePath with administrator privileges
    end run
    """

    @discardableResult
    static func openFinderGetInfo(at path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return false }
        guard FileManager.default.fileExists(atPath: trimmed) else { return false }
        return runOSAScript(finderGetInfoScript, arguments: [trimmed], wait: false).succeeded
    }

    static func isTrustedSystemLaunchDaemonPlist(_ path: String) -> Bool {
        canonicalSystemLaunchDaemonPlist(from: path) != nil
    }

    static func isTrustedGlobalLaunchAgentPlist(_ path: String) -> Bool {
        canonicalGlobalLaunchAgentPlist(from: path) != nil
    }

    static func isTrustedLaunchdLabel(_ label: String) -> Bool {
        guard (1...256).contains(label.count) else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._@+-"))
        return label.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    @discardableResult
    static func toggleSystemLaunchDaemon(path: String, label: String, enable: Bool) -> Bool {
        guard isTrustedLaunchdLabel(label),
              let canonicalPath = canonicalSystemLaunchDaemonPlist(from: path)
        else {
            return false
        }

        let action = enable ? "enable" : "disable"
        let plistFlag = enable ? "false" : "true"
        return runOSAScript(
            toggleSystemLaunchDaemonScript,
            arguments: [action, label, canonicalPath, plistFlag],
            wait: true
        ).succeeded
    }

    @discardableResult
    static func toggleGlobalLaunchAgent(path: String, label: String, enable: Bool, uid: uid_t = getuid()) -> Bool {
        guard isTrustedLaunchdLabel(label),
              let canonicalPath = canonicalGlobalLaunchAgentPlist(from: path)
        else {
            return false
        }
        let action = enable ? "enable" : "disable"
        let plistFlag = enable ? "false" : "true"
        return runOSAScript(
            toggleGlobalLaunchAgentScript,
            arguments: [action, label, canonicalPath, plistFlag, String(uid)],
            wait: true
        ).succeeded
    }

    static func runLaunchctlWithAdministratorPrivileges(_ arguments: [String]) -> TaskRunResult {
        guard !arguments.isEmpty else { return .failure("Invalid launchctl request.") }
        let result = runOSAScript(privilegedLaunchctlScript, arguments: arguments, wait: true)
        return result.succeeded ? .success : .failure(privilegeFailureMessage(result.errorText))
    }

    static func runLaunchctlSequenceWithAdministratorPrivileges(_ commands: [[String]]) -> TaskRunResult {
        guard !commands.isEmpty, commands.allSatisfy({ !$0.isEmpty }) else {
            return .failure("Invalid launchctl request.")
        }
        let command = commands.map { arguments in
            (["/bin/launchctl"] + arguments)
                .map(shellQuoted)
                .joined(separator: " ")
        }
        .joined(separator: " && ")
        return runCommandWithAdministratorPrivileges(command)
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func runCommandWithAdministratorPrivileges(_ command: String) -> TaskRunResult {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure("Task execution failed.")
        }

        let result = runOSAScript(privilegedZshScript, arguments: [trimmed], wait: true)
        if result.succeeded {
            return .success
        }
        return .failure(privilegeFailureMessage(result.errorText))
    }

    static func canonicalSystemLaunchDaemonPlist(from path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }

        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: trimmed, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return nil
        }

        let directory = URL(fileURLWithPath: systemLaunchDaemonsDirectory, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()

        guard file.pathExtension.lowercased() == "plist" else { return nil }
        guard file.deletingLastPathComponent().path == directory.path else { return nil }
        return file.path
    }

    static func canonicalGlobalLaunchAgentPlist(from path: String) -> String? {
        canonicalPlist(from: path, inside: globalLaunchAgentsDirectory)
    }

    private static func canonicalPlist(from path: String, inside directoryPath: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: trimmed, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }

        let directory = URL(fileURLWithPath: directoryPath, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        let file = URL(fileURLWithPath: trimmed)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        guard file.pathExtension.lowercased() == "plist",
              file.deletingLastPathComponent().path == directory.path
        else { return nil }
        return file.path
    }

    private struct OSAResult {
        let status: Int32
        let errorText: String

        var succeeded: Bool { status == 0 }
    }

    private static func runOSAScript(_ source: String, arguments: [String], wait: Bool) -> OSAResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: osascriptPath)
        process.arguments = ["-e", source, "--"] + arguments
        process.standardInput = FileHandle.nullDevice

        let errorPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        if wait {
            process.standardError = errorPipe
        } else {
            process.standardError = FileHandle.nullDevice
        }

        do {
            try process.run()
        } catch {
            return OSAResult(status: -1, errorText: error.localizedDescription)
        }

        guard wait else {
            return OSAResult(status: 0, errorText: "")
        }

        let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errorText = String(data: errorData, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return OSAResult(status: process.terminationStatus, errorText: errorText)
    }

    private static func privilegeFailureMessage(_ errorText: String) -> String {
        let lowered = errorText.lowercased()
        if lowered.contains("user canceled")
            || lowered.contains("user cancelled")
            || errorText.contains("-128") {
            return "Administrator authorization was canceled."
        }
        if errorText.isEmpty {
            return "Unable to run this task with administrator privileges."
        }
        return errorText
    }
}
