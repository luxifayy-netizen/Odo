// INPUT: Path to a plain .jsonl or Zstandard-compressed .jsonl.zst session transcript/rollout file.
// OUTPUT: Raw UTF-8 Data (memory-mapped for plain files; pipefail-verified zstd+grep filtered bytes for .zst), returning nil on I/O or decompression failure.
// POS: Safe zero-truncation file & zstd reader in Sources/TokenMonitorCore/Utilities/ZstdDecompressor.swift.

import Foundation

public enum ZstdDecompressor {
    // Allow one second per 16 MiB of compressed input for large, cold scans.
    static func timeoutSeconds(forCompressedBytes bytes: Int) -> TimeInterval {
        min(240.0, max(20.0, Double(bytes) / (16.0 * 1024 * 1024)))
    }

    /// Reads full UTF-8 bytes for plain `.jsonl` via `mappedIfSafe` (zero mid-file truncation),
    /// or streams `.jsonl.zst` through `zstd -dc | grep` with `pipefail` so decompression failures return `nil`
    /// while valid zero-match sessions return empty `Data()`.
    public static func readLogData(at url: URL, provider: ProviderID? = nil) async -> Data? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }

        if url.pathExtension.lowercased() == "zst" {
            guard let zstdBin = ProcessRunner.resolveExecutable("zstd") else {
                return nil
            }
            let script: String
            if provider == .codex {
                // pipefail ensures corrupt/incomplete zstd exits non-zero (returning nil so we don't cache bad state),
                // while grep exit 1 (no token_count lines yet) is normalized to exit 0.
                script = """
                set -o pipefail
                "$ZSTD_BIN" -dc -- "$TARGET_FILE" | { LC_ALL=C /usr/bin/grep -F -e '"token_count"' -e '"session_meta"' -e '"turn_context"' || test $? -eq 1; }
                """
            } else {
                script = """
                exec "$ZSTD_BIN" -dc -- "$TARGET_FILE"
                """
            }
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard let res = try? await ProcessRunner.run(
                executable: "/bin/zsh",
                arguments: ["-c", script],
                environment: [
                    "ZSTD_BIN": zstdBin,
                    "TARGET_FILE": url.path
                ],
                timeout: timeoutSeconds(forCompressedBytes: bytes)
            ), res.exitCode == 0, !res.timedOut else {
                return nil
            }
            return res.stdout
        } else {
            return try? Data(contentsOf: url, options: [.mappedIfSafe])
        }
    }
}
