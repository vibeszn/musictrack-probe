import Foundation

/// The app and iOS builds, so results seen on a beta can be told apart from later ones.
enum DeviceInfo {
    static var appVersion: String { info("CFBundleShortVersionString") }
    static var appBuild: String { info("CFBundleVersion") }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// For example "24A5279h"; betas end in a lowercase letter.
    static var systemBuild: String { sysctl("kern.osversion") }

    /// Apple's hardware identifier, for example "iPhone17,2".
    static var model: String { sysctl("hw.machine") }

    private static func info(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "missing"
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: buffer)
    }
}
