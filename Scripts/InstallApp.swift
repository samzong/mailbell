import Darwin

guard CommandLine.arguments.count == 3, CommandLine.arguments.dropFirst().allSatisfy({ $0.hasSuffix(".app") }) else {
    fputs("usage: swift Scripts/InstallApp.swift <staged.app> <destination.app>\n", stderr)
    exit(2)
}

let staged = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]
let operation = access(destination, F_OK) == 0 ? RENAME_SWAP : RENAME_EXCL
guard renamex_np(staged, destination, UInt32(operation)) == 0 else {
    perror("Could not install Mailbell")
    exit(1)
}
