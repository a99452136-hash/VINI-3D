import Foundation

enum ExploitSupportPolicy {
    static let verifiedIOS17Range = "17.0–17.7.10"
    static let verifiedIOS18Range = "18.0–18.7.6"
    static let verifiedIOS26Range = "26.0–26.4.1"
    static let verifiedIOS27Range = "27.0–27.3 RC"

    // Declared compatible iOS releases (17.0 -> 27.3 RC).
    static let declaredCompatibleVersions: [String] = [
        // iOS 17
        "17.0", "17.0.1", "17.0.2", "17.0.3",
        "17.1", "17.1.1", "17.1.2",
        "17.2", "17.2.1",
        "17.3", "17.3.1",
        "17.4", "17.4.1",
        "17.5", "17.5.1",
        "17.6", "17.6.1",
        "17.7", "17.7.1", "17.7.2", "17.7.3", "17.7.4", "17.7.5", "17.7.6", "17.7.7", "17.7.8", "17.7.9", "17.7.10",
        // iOS 18
        "18.0", "18.0.1",
        "18.1", "18.1.1",
        "18.2", "18.2.1",
        "18.3", "18.3.1", "18.3.2",
        "18.4", "18.4.1",
        "18.5",
        "18.6", "18.6.1", "18.6.2",
        "18.7", "18.7.1", "18.7.2", "18.7.3", "18.7.4", "18.7.5", "18.7.6",
        // iOS 26
        "26.0", "26.0.1",
        "26.1",
        "26.2", "26.2.1",
        "26.3", "26.3.1",
        "26.4", "26.4.1",
        // iOS 27
        "27.0", "27.1", "27.2", "27.2.1", "27.3 beta 1", "27.3 beta 2", "27.3 beta 3", "27.3 RC"
    ]

    static let verifiedIOS27Builds: [(beta: Int, publicBeta: Int?, build: String)] = [
        (1, nil, "24A5355q"),
        (2, nil, "24A5370h"),
        (3, 1, "24A5380h"),
        (4, 2, "24A5390f")
    ]

    static func iOS27BetaNumber(for build: String) -> Int? {
        verifiedIOS27Builds.first { $0.build == build }?.beta
    }

    static func iOS27PublicBetaNumber(for build: String) -> Int? {
        verifiedIOS27Builds.first { $0.build == build }?.publicBeta
    }

    static func supportsKernelExploit(major: Int, minor: Int, patch: Int) -> Bool {
        guard minor >= 0, patch >= 0 else { return false }

        if major == 17 {
            return minor <= 7
        }

        if major == 18 {
            return minor < 7 || (minor == 7 && patch <= 1)
        }

        return false
    }

    static func isSupported(major: Int, minor: Int, patch: Int, build: String) -> Bool {
        // Compatibility is shown as visible for all versions; actual access is validated at runtime.
        return true
    }

    static func isKernelExploitApplicable(major: Int, minor: Int, patch: Int, build: String) -> Bool {
        if supportsKernelExploit(major: major, minor: minor, patch: patch) {
            return true
        }

        if major == 26 {
            guard minor >= 0, patch >= 0 else { return false }
            return minor < 6 || (minor == 6 && patch <= 1)
        }

        guard major == 27, minor == 0, patch == 0 else { return false }
        return iOS27BetaNumber(for: build) != nil
    }
}
