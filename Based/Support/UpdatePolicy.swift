import Foundation

/// When Based may update itself, and from where. Pinned in code so a changed default or a feed URL in the user
/// defaults can't point the updater elsewhere (pattern from gesto's UpdatePolicy).
enum UpdatePolicy {
    /// Empty in a build from source: no feed is allowed, so the updater stays off.
    static let host = ""
    static let pathPrefix = "/ac/based-updates/raw/branch/"

    /// The feed and the archives must both be https on the one host, under the updates repo, on the default port.
    static func isAllowed(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && url.port == nil && url.user == nil && url.password == nil
            && url.path.hasPrefix(pathPrefix) && !url.path.contains("/../") && !url.path.contains("/./")
            && url.query == nil && url.fragment == nil
    }

    /// Nil when the updater may start, else why it stays off. `info` is the bundle's Info.plist.
    static func refusal(info: [String: Any], bundleID: String?, inBundle: Bool) -> String? {
        guard inBundle, bundleID == "ac.based" else { return "not the installed Based app" }
        guard let feed = info["SUFeedURL"] as? String, let url = URL(string: feed), isAllowed(url) else {
            return "no allowed update feed"
        }
        guard let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32 else {
            return "no update signing key"
        }
        // Signed archives AND a signed feed, checked before extraction; a feed-signature failure never expires into
        // Sparkle's unsigned fallback (0 = never). System profiling stays off.
        guard (info["SURequireSignedFeed"] as? Bool) == true, (info["SUVerifyUpdateBeforeExtraction"] as? Bool) == true,
              (info["SUSignedFeedFailureExpirationInterval"] as? Int) == 0 else {
            return "update verification is not fully required"
        }
        guard (info["SUEnableSystemProfiling"] as? Bool) != true else { return "system profiling must stay off" }
        guard let build = info["CFBundleVersion"] as? String, isReleaseBuildNumber(build) else {
            return "build number is not a release number"
        }
        return nil
    }

    /// Sparkle orders builds by CFBundleVersion: a plain increasing number (the commit count, `just build`).
    static func isReleaseBuildNumber(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 9 && s.allSatisfy { ("0"..."9").contains($0) } && s.first != "0"
    }
}
