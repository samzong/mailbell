import Darwin
import Foundation

guard CommandLine.arguments.count == 3, CommandLine.arguments.dropFirst().allSatisfy({ $0.hasSuffix(".app") }) else {
    fputs("usage: swift Scripts/InstallApp.swift <staged.app> <destination.app>\n", stderr)
    exit(2)
}

let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])

func install() throws {
    // Ctrl-C must not stop the script before it removes its temporary folder.
    for signalNumber in [SIGHUP, SIGINT, SIGTERM] {
        signal(signalNumber, SIG_IGN)
    }

    let files = FileManager.default
    // macOS provides this temporary folder on the volume of the destination, so the rename is atomic.
    // For a symlink, it would use the volume of the link itself.
    let temporary = try files.url(
        for: .itemReplacementDirectory,
        in: .userDomainMask,
        appropriateFor: destination.deletingLastPathComponent().resolvingSymlinksInPath(),
        create: true
    )
    // After an upgrade, the folder holds the previous app.
    defer {
        do {
            try files.removeItem(at: temporary)
        } catch {
            fputs("warning: could not remove \(temporary.path): \(error.localizedDescription)\n", stderr)
        }
    }

    let replacement = temporary.appendingPathComponent(destination.lastPathComponent)
    try files.copyItem(at: staged, to: replacement)
    let operation = access(destination.path, F_OK) == 0 ? RENAME_SWAP : RENAME_EXCL
    guard renamex_np(replacement.path, destination.path, UInt32(operation)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

do {
    try install()
} catch {
    fputs("Could not install \(destination.path): \(error.localizedDescription)\n", stderr)
    exit(1)
}
