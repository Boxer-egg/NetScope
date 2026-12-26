import Foundation
import Darwin

struct ProcessIdentity: Equatable {
    let exePath: String
    let appBundlePath: String?
    let displayName: String
}

/// Resolves process executable paths via proc_pidpath, finds the enclosing
/// outermost .app bundle (e.g. Clash Verge.app for verge-mihomo), and reads the
/// real Info.plist display name. Thread-safe and cached per pid.
final class ProcessIdentityService {
    static let shared = ProcessIdentityService()

    private var cacheByPid: [Int32: ProcessIdentity?] = [:]
    private var bundlePathByName: [String: String] = [:]
    private let lock = NSLock()
    private let cacheLimit = 3000

    private init() {}

    /// Outer-most .app bundle enclosing an executable path, if any.
    static func enclosingAppBundle(fromExecutablePath path: String) -> String? {
        let components = path.split(separator: "/").map(String.init)
        guard let firstAppIndex = components.firstIndex(where: { $0.lowercased().hasSuffix(".app") }) else {
            return nil
        }
        let bundleComponents = Array(components[0...firstAppIndex])
        return "/" + bundleComponents.joined(separator: "/")
    }

    func identity(forPid pid: Int, fallbackName: String) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        let key = Int32(pid)

        lock.lock()
        let cached = cacheByPid[key]
        lock.unlock()

        var resolved: ProcessIdentity? = nil
        if let cached {
            resolved = cached
        } else {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let length = proc_pidpath(key, &buffer, UInt32(MAXPATHLEN))

            if length > 0 {
                let exePath = String(cString: buffer)
                let bundlePath = Self.enclosingAppBundle(fromExecutablePath: exePath)
                var name: String = fallbackName
                if let bundlePath = bundlePath {
                    let bundleName = Self.readBundleDisplayName(bundlePath: bundlePath)
                    name = bundleName.isEmpty ? (fallbackName.isEmpty ? URL(fileURLWithPath: exePath).lastPathComponent : fallbackName) : bundleName
                } else if fallbackName.isEmpty {
                    name = URL(fileURLWithPath: exePath).lastPathComponent
                }
                resolved = ProcessIdentity(exePath: exePath, appBundlePath: bundlePath, displayName: name)
            }

            lock.lock()
            if cacheByPid.count >= cacheLimit {
                cacheByPid.removeAll(keepingCapacity: true)
            }
            cacheByPid[key] = resolved
            lock.unlock()
        }

        return mergeFallback(resolved, fallbackName: fallbackName)
    }

    /// Never call while holding `lock` — locks internally.
    private func mergeFallback(_ identity: ProcessIdentity?, fallbackName: String) -> ProcessIdentity? {
        guard let identity = identity else { return nil }
        let result = ProcessIdentity(
            exePath: identity.exePath,
            appBundlePath: identity.appBundlePath,
            displayName: identity.displayName.isEmpty ? fallbackName : identity.displayName
        )
        lock.lock()
        if let bundlePath = result.appBundlePath {
            bundlePathByName[result.displayName] = bundlePath
        }
        lock.unlock()
        return result
    }

    /// Returns the enclosing .app bundle path for a resolved display name, used for icon lookup.
    func appBundlePath(forProcessName name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return bundlePathByName[name]
    }

    func executablePath(forPid pid: Int) -> String? {
        identity(forPid: pid, fallbackName: "")?.exePath
    }

    private static func readBundleDisplayName(bundlePath: String) -> String {
        guard let bundle = Bundle(path: bundlePath) else { return "" }
        if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, !display.isEmpty {
            return display
        }
        if let name = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, !name.isEmpty {
            return name
        }
        return ""
    }
}
