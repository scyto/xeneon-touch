import Foundation

// Whether GitHub has a newer version of this app: a release, or a dev build (a pre-release tagged mac-dev-<sha>, see
// scripts/publish-dev.sh).

// [1, 2, 3] for v1.2.3, nil for anything else.
func releaseVersion(_ label: String) -> [Int]? {
    guard label.hasPrefix("v") else { return nil }
    let parts = label.dropFirst().split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    return parts.count == 3 && !parts.contains(nil) ? parts.map { $0! } : nil
}

struct AvailableUpdate: Equatable {
    let label: String     // v0.3.0 or dev-1a2b3c4
    let tag: String, asset: String
    let sha256: String?   // as GitHub lists it

    var page: URL { Updates.page.appendingPathComponent("tag/\(tag)") }
    var download: URL { Updates.page.appendingPathComponent("download/\(tag)/\(asset)") }
}

enum Updates {
    static let page = URL(string: "https://github.com/scyto/xeneon-touch/releases")!
    static let api = "https://api.github.com/repos/scyto/xeneon-touch"
    private static let devTag = "mac-dev-"

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String, digest: String? }
        let tag_name: String, draft: Bool, published_at: String?, assets: [Asset]
    }

    private struct Comparison: Decodable { let status: String }

    // The newest release or dev build that has this app. Pre-releases count: until the app is notarised, all of them are.
    static func newest(_ json: Data, devBuilds: Bool) throws -> AvailableUpdate? {
        let found: [(update: AvailableUpdate, published: String)] = try JSONDecoder().decode([Release].self, from: json).compactMap { r in
            let label: String
            if devBuilds {
                let commit = r.tag_name.dropFirst(devTag.count)
                guard r.tag_name.hasPrefix(devTag), commit.count >= 7, commit.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
                label = "dev-\(commit)"
            } else {
                guard releaseVersion(r.tag_name) != nil else { return nil }
                label = r.tag_name
            }
            let name = "XeneonTouch-\(devBuilds ? label : String(label.dropFirst())).zip"
            guard !r.draft, let asset = r.assets.first(where: { $0.name == name }) else { return nil }
            let sha256 = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
            return (AvailableUpdate(label: label, tag: r.tag_name, asset: name, sha256: sha256), r.published_at ?? "")
        }
        return found.max { a, b in
            devBuilds ? a.published < b.published : releaseVersion(a.update.label)!.lexicographicallyPrecedes(releaseVersion(b.update.label)!)
        }?.update
    }

    // What to compare the newest dev build with: this app's tag or commit.
    static func gitRef(_ label: String) -> String {
        label.replacingOccurrences(of: "dev-", with: "").replacingOccurrences(of: "-dirty", with: "")
    }

    // This app already has everything in that commit.
    static func hasCommit(_ json: Data) throws -> Bool {
        ["behind", "identical"].contains(try JSONDecoder().decode(Comparison.self, from: json).status)
    }

    // A newer version, or nil. `version` is the last release this app was built on, without the v.
    // `get` returns nil for what GitHub doesn't know.
    static func find(label: String, version: String, devBuilds: Bool, get: (String) async throws -> Data?) async throws -> AvailableUpdate? {
        guard let list = try await get("/releases?per_page=50"), let newest = try newest(list, devBuilds: devBuilds), newest.label != label else { return nil }
        if devBuilds {
            // Page 2 leaves out the changed files. A build of a commit GitHub doesn't know can't be compared: offer the newest.
            if let comparison = try await get("/compare/\(gitRef(label))...\(gitRef(newest.label))?per_page=1&page=2"), try hasCommit(comparison) { return nil }
            return newest
        }
        return releaseVersion("v\(version)").map { $0.lexicographicallyPrecedes(releaseVersion(newest.label)!) } ?? true ? newest : nil
    }
}
