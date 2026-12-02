import AppKit

enum DcastAppCommand: String {
    case quit
    case wait
    case running
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(EXIT_FAILURE)
}

func waitUntil(_ condition: () -> Bool) -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    return true
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let command = DcastAppCommand(rawValue: arguments[1]) else {
    fail("Usage: dcast-app.swift quit|wait|running <bundle ID> <app path>")
}
let bundleID = arguments[2]
let bundleURL = URL(filePath: arguments[3], directoryHint: .isDirectory).resolvingSymlinksInPath()

func runningApps() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
        $0.bundleURL?.resolvingSymlinksInPath() == bundleURL && !$0.isTerminated
    }
}

switch command {
case .running:
    exit(runningApps().isEmpty ? EXIT_FAILURE : EXIT_SUCCESS)
case .quit:
    for app in runningApps() where !app.terminate() && !app.isTerminated {
        fail("Dcast declined to quit.")
    }
    guard waitUntil({ runningApps().isEmpty }) else { fail("Dcast is still running.") }
case .wait:
    guard waitUntil({ runningApps().contains(where: \.isFinishedLaunching) }) else {
        fail("Dcast did not finish launching.")
    }
}
