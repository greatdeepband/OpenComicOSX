import Foundation

/// Runs `lsar`, `unar` and `tar` and reads single files out of archives.
enum ArchiveTool {
    struct Entry { let name: String, index: Int, size: Int }

    static func path(_ name: String) -> String? {
        let bundled = Bundle.main.resourcePath.map { $0 + "/bin/" + name }
        return [bundled, "/opt/homebrew/bin/" + name, "/usr/local/bin/" + name].compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Files in a RAR or 7z archive.
    static func list(_ url: URL) -> [Entry]? {
        guard let lsar = path("lsar"), let json = run(lsar, ["-j", url.path]),
              let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let contents = root["lsarContents"] as? [[String: Any]] else { return nil }
        return contents.compactMap { e in
            guard let name = e["XADFileName"] as? String, let index = e["XADIndex"] as? Int,
                  (e["XADIsDirectory"] as? Bool) != true else { return nil }
            return Entry(name: name, index: index, size: (e["XADFileSize"] as? Int) ?? 0)
        }
    }

    /// One file of a RAR or 7z archive. It is asked for by number: a name would
    /// be read as a wildcard, and folders like "Bad Boy [complete]" never match.
    static func extract(_ entry: Entry, from url: URL) -> Data? {
        guard let unar = path("unar") else { return nil }
        return run(unar, ["-quiet", "-no-recursion", "-output-directory", "-", "-indexes", url.path, String(entry.index)])
    }

    static func listTar(_ url: URL) -> [String]? {
        run("/usr/bin/tar", ["-tf", url.path]).map { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) }
    }

    /// One file of a tar archive. `--` ends the options, so a file named like an
    /// option cannot be taken for one; wildcard characters are escaped.
    static func extractTar(_ name: String, from url: URL) -> Data? {
        var pattern = ""
        for c in name { if "*?[]\\".contains(c) { pattern.append("\\") }; pattern.append(c) }
        return run("/usr/bin/tar", ["-xOf", url.path, "--", pattern])
    }

    /// Runs a tool and returns what it printed, or nil if it failed or took too long.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 30, limit: Int = 512 << 20) -> Data? {
        let task = Process(), out = Pipe()
        task.executableURL = URL(fileURLWithPath: tool)
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let pid = task.processIdentifier
        let watchdog = DispatchWorkItem { if task.isRunning { kill(pid, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        var data = Data()
        while case let chunk = out.fileHandleForReading.availableData, !chunk.isEmpty {
            data.append(chunk)
            if data.count > limit { kill(pid, SIGKILL); break }   // a few bytes that unpack to gigabytes
        }
        task.waitUntilExit()
        watchdog.cancel()
        return task.terminationStatus == 0 ? data : nil
    }
}
