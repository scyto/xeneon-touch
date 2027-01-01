import Foundation

// Whether GitHub has a newer version of this app: a release, or the newest build of the dev branch. Dev builds are private
// drafts, so those are found through the public list of build artifacts. Nothing is downloaded or installed.

// [1, 2, 3] for v1.2.3, nil for anything else.
func releaseVersion(_ label: String) -> [Int]? {
    guard label.hasPrefix("v") else { return nil }
    let parts = label.dropFirst().split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    return parts.count == 3 && !parts.contains(nil) ? parts.map { $0! } : nil
}

enum Updates {
    static let page = "https://github.com/scyto/xeneon-touch/releases"
    static let api = "https://api.github.com/repos/scyto/xeneon-touch"

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String }
        let tag_name: String, draft: Bool, assets: [Asset]
    }

    private struct Artifacts: Decodable {
        struct Artifact: Decodable {
            struct Run: Decodable { let repository_id: Int, head_repository_id: Int, head_branch: String?, head_sha: String }
            let name: String, workflow_run: Run?
        }
        let artifacts: [Artifact]
    }

    private struct Comparison: Decodable { let status: String }

    // The newest release that has this app, e.g. v0.3.0. Pre-releases count: until the app is notarised, all of them are.
    static func newestRelease(_ json: Data) throws -> String? {
        try JSONDecoder().decode([Release].self, from: json)
            .filter { r in !r.draft && releaseVersion(r.tag_name) != nil && r.assets.contains { $0.name == "XeneonTouch-\(r.tag_name.dropFirst()).zip" } }
            .map(\.tag_name)
            .max { releaseVersion($0)!.lexicographicallyPrecedes(releaseVersion($1)!) }
    }

    // The commit of the dev branch's newest Mac build. The list has the newest first, and holds other branches' builds too.
    static func newestDevCommit(_ json: Data) throws -> String? {
        try JSONDecoder().decode(Artifacts.self, from: json).artifacts.first { a in
            guard a.name == "app", let run = a.workflow_run else { return false }
            return run.head_branch == "dev" && run.head_repository_id == run.repository_id && run.head_sha.count == 40 && run.head_sha.allSatisfy(\.isHexDigit)
        }?.workflow_run?.head_sha
    }

    // What to compare the newest dev build with: this app's tag or commit.
    static func gitRef(_ label: String) -> String {
        label.replacingOccurrences(of: "dev-", with: "").replacingOccurrences(of: "-dirty", with: "")
    }

    // This app already has everything in that commit.
    static func hasCommit(_ json: Data) throws -> Bool {
        ["behind", "identical"].contains(try JSONDecoder().decode(Comparison.self, from: json).status)
    }

    // The label of a newer version, or nil. `version` is the last release this app was built on, without the v.
    // `get` returns nil for what GitHub doesn't know.
    static func find(label: String, version: String, devBuilds: Bool, get: (String) async throws -> Data?) async throws -> String? {
        if devBuilds {
            guard let list = try await get("/actions/artifacts?name=app&per_page=100"), let commit = try newestDevCommit(list) else { return nil }
            let newest = "dev-\(commit.prefix(7))"
            // Page 2 leaves out the changed files. A build of a commit GitHub doesn't know can't be compared: offer the newest.
            if newest == label { return nil }
            if let comparison = try await get("/compare/\(gitRef(label))...\(commit)?per_page=1&page=2"), try hasCommit(comparison) { return nil }
            return newest
        }
        guard let list = try await get("/releases?per_page=30"), let newest = try newestRelease(list) else { return nil }
        return releaseVersion("v\(version)").map { $0.lexicographicallyPrecedes(releaseVersion(newest)!) } ?? true ? newest : nil
    }
}
