import Foundation

enum SignatureStatus: String, Equatable {
    case verified
    case adHoc
    case unsigned
    case invalid
    case unknown

    var displayName: String {
        switch self {
        case .verified: return String(localized: "Verified", bundle: .module)
        case .adHoc: return String(localized: "Ad Hoc (self-signed)", bundle: .module)
        case .unsigned: return String(localized: "Unsigned", bundle: .module)
        case .invalid: return String(localized: "Signature invalid", bundle: .module)
        case .unknown: return String(localized: "Unverified", bundle: .module)
        }
    }
}

struct CodeSignatureInfo: Equatable {
    let status: SignatureStatus
    let developer: String
    let details: String?

    var statusDescription: String {
        if status == .verified, let details = details {
            if details == "Notarized" {
                return String(localized: "Verified · Notarized by Apple", bundle: .module)
            }
            if details == "Apple" {
                return String(localized: "Verified · Apple system component", bundle: .module)
            }
            if details == "App Store" {
                return String(localized: "Verified · App Store", bundle: .module)
            }
            return "\(status.displayName) · \(details)"
        }
        return status.displayName
    }
}

/// Runs `codesign` / `spctl` off the main thread on a 2-worker budget, caching
/// results per executable path for the session. Triggered on-demand (lazy).
@MainActor
final class CodeSignatureService: ObservableObject {
    static let shared = CodeSignatureService()

    @Published private(set) var infoByPath: [String: CodeSignatureInfo] = [:]
    @Published private(set) var checkingPaths: Set<String> = []

    private let queue = DispatchQueue(label: "netscope.codesign", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 2)

    private init() {}

    func info(forPath path: String?) -> CodeSignatureInfo? {
        guard let path = path else { return nil }
        return infoByPath[path]
    }

    func requestVerification(forPath path: String) {
        guard !path.isEmpty, infoByPath[path] == nil, !checkingPaths.contains(path) else { return }
        checkingPaths.insert(path)

        queue.async { [slots] in
            slots.wait()
            defer { slots.signal() }
            let result = Self.inspect(path: path)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.checkingPaths.remove(path)
                self.infoByPath[path] = result
            }
        }
    }

    // MARK: - Inspection (background)

    private struct ToolResult {
        let status: Int32
        let stderr: String
    }

    nonisolated private static func runTool(_ launchPath: String, _ args: [String], timeout: TimeInterval = 5.0) -> ToolResult? {
        let p = Process()
        let errPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errPipe

        do {
            try p.run()
        } catch {
            return nil
        }

        // Hard timeout: terminate then SIGKILL if still stuck
        let work = DispatchWorkItem {
            if p.isRunning {
                p.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: work)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 1.5) {
            if p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
        }

        let data = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        work.cancel()
        return ToolResult(status: p.terminationStatus, stderr: String(data: data, encoding: .utf8) ?? "")
    }

    private static let authorityRegex = try! NSRegularExpression(pattern: #"^Authority=(.+)$"#, options: .anchorsMatchLines)
    private static let teamIdRegex = try! NSRegularExpression(pattern: #"^TeamIdentifier=(.+)$"#, options: .anchorsMatchLines)
    private static let signerRegex = try! NSRegularExpression(pattern: #"^.+?: (.+) \([A-Z0-9]{10}\)$"#)

    nonisolated private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    nonisolated static func inspect(path: String) -> CodeSignatureInfo {
        guard let display = runTool("/usr/bin/codesign", ["-dvv", path]) else {
            return CodeSignatureInfo(status: .unknown, developer: "Unknown", details: nil)
        }

        if display.status != 0 {
            if display.stderr.contains("code object is not signed at all") {
                return CodeSignatureInfo(status: .unsigned, developer: "—", details: nil)
            }
            return CodeSignatureInfo(status: .unknown, developer: "Unknown", details: nil)
        }

        guard let verify = runTool("/usr/bin/codesign", ["--verify", path]) else {
            return CodeSignatureInfo(status: .unknown, developer: "Unknown", details: nil)
        }
        if verify.status != 0 {
            let detail = verify.stderr
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.contains("Authority=") }
            return CodeSignatureInfo(status: .invalid, developer: "Unknown", details: detail)
        }

        let authorities = authorityRegex
            .matches(in: display.stderr, range: NSRange(display.stderr.startIndex..., in: display.stderr))
            .compactMap { match -> String? in
                guard let r = Range(match.range(at: 1), in: display.stderr) else { return nil }
                return String(display.stderr[r])
            }

        guard let leaf = authorities.first else {
            return CodeSignatureInfo(status: .adHoc, developer: "Self-signed / Ad Hoc", details: nil)
        }

        let teamId = firstMatch(teamIdRegex, in: display.stderr) ?? ""
        var signer = leaf
        if let m = try? signerRegex.firstMatch(in: leaf, range: NSRange(leaf.startIndex..., in: leaf)),
           let r = Range(m.range(at: 1), in: leaf) {
            signer = String(leaf[r])
        }

        if leaf.hasSuffix("Software Signing") {
            return CodeSignatureInfo(status: .verified, developer: "Apple", details: "Apple")
        }
        if leaf == "Apple Mac OS Application Signing" {
            return CodeSignatureInfo(status: .verified, developer: signer == leaf ? "App Store" : signer, details: "App Store")
        }

        // Developer ID / other signing authority: check Gatekeeper notarization
        var details = "Developer ID"
        if let spctl = runTool("/usr/sbin/spctl", ["-a", "-vvv", "--type", "execute", path]) {
            if spctl.stderr.contains("source=Notarized Developer ID") {
                details = "Notarized"
            } else if spctl.status != 0 {
                details = "Developer ID"
            }
        }
        let developer = teamId.isEmpty || teamId == "not set" ? signer : "\(signer)"
        return CodeSignatureInfo(status: .verified, developer: developer, details: details)
    }
}
