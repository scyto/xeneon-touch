import AppKit
import CryptoKit
import Security

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Replaces this app with a newer one from GitHub and starts it. Only takes an app that matches the checksum GitHub lists and is
// signed by the same team as this copy.
enum UpdateInstaller {
    struct Prepared { let app: URL, folder: URL }

    // Downloads and checks the new app, in a temporary folder on this app's volume.
    static func prepare(_ update: AvailableUpdate) async throws -> Prepared {
        guard let expected = update.sha256 else { throw UpdateError("GitHub lists no checksum for it.") }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 600
        config.httpAdditionalHeaders = ["User-Agent": "XeneonTouch"]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (zip, response) = try await session.download(from: update.download)
        defer { try? FileManager.default.removeItem(at: zip) }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError("GitHub answered \(code).") }
        let hash = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard hash == expected else { throw UpdateError("The download is damaged.") }

        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: Bundle.main.bundleURL, create: true)
        do {
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = ["-x", "-k", zip.path, folder.path]
            try ditto.run()
            ditto.waitUntilExit()
            guard ditto.terminationStatus == 0 else { throw UpdateError("The download couldn't be unpacked.") }
            let app = folder.appendingPathComponent("XeneonTouch.app")
            try checkSignature(app)
            guard Bundle(url: app)?.object(forInfoDictionaryKey: "XeneonVersion") as? String == update.label else {
                throw UpdateError("The download is another version.")
            }
            return Prepared(app: app, folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    // Swaps the two apps in one step: the driver belongs to the app at this path, so there must always be one. Then quits;
    // a shell waits for that, starts the new app and deletes the old one.
    static func swapAndRestart(_ new: Prepared) throws {
        let path = Bundle.main.bundlePath
        guard renamex_np(new.app.path, path, UInt32(RENAME_SWAP)) == 0 else {
            let reason = String(cString: strerror(errno))
            try? FileManager.default.removeItem(at: new.folder)
            throw UpdateError("The app couldn't be replaced: \(reason).")
        }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; /usr/bin/open "$2"; rm -rf "$3""#,
                           "sh", "\(ProcessInfo.processInfo.processIdentifier)", path, new.folder.path]
        do { try shell.run() } catch {
            _ = renamex_np(new.app.path, path, UInt32(RENAME_SWAP))
            try? FileManager.default.removeItem(at: new.folder)
            throw error
        }
        NSApp.terminate(nil)
    }

    private static func checkSignature(_ app: URL) throws {
        guard let team = ownTeam() else { throw UpdateError("This copy isn't signed by a team, so it can't check the new one.") }
        // Not this app's own requirement: that names the kind of certificate, which changes once releases are notarised.
        let text = "anchor apple generic and identifier \"com.alexbal.XeneonTouch\" and certificate leaf[subject.OU] = \"\(team)\""
        var code: SecStaticCode?, requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw UpdateError("The download isn't signed by this app's developer.")
        }
    }

    private static func ownTeam() -> String? {
        var code: SecCode?, file: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
