//
//  ProcessTestHooks.swift
//  Notes
//
//  Only in the build of Integration/process-test.py. The test cannot look into
//  the app's containers without the system asking the person for permission, so
//  app and tool do it for the test, through files in their own App Group:
//
//      launch-config  read once at the start: how to behave this time
//      control        read on SIGUSR1: what to do now
//      events.log     what the app did, one line each
//

#if NOTES_PROCESS_TEST
import AppKit
import Foundation

enum ProcessTestHooks {
    struct Options: Sendable {
        /// No window and no Dock icon, however the app was started.
        var isSilent = false
        /// Never answer the tool.
        var neverServes = false
        var serveDelay: Duration = .zero
        var idleLimit: Duration?
    }

    private static let folder: URL? = ProcessTestIdentity.container?.appending(path: "test")

    static let options: Options = {
        var options = Options()
        let text = folder.flatMap { try? String(contentsOf: $0.appending(path: "launch-config"), encoding: .utf8) }
        for line in (text ?? "").split(separator: "\n") {
            let parts = line.split(separator: "=")
            let seconds = parts.count > 1 ? Double(parts[1]).map(Duration.seconds) : nil
            switch parts.first {
            case "silent": options.isSilent = true
            case "no-serve": options.neverServes = true
            case "serve-delay": options.serveDelay = seconds ?? .zero
            case "idle": options.idleLimit = seconds
            default: break
            }
        }
        return options
    }()

    /// Every run of the test app starts with the settings of a new installation.
    static func prepare() {
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
    }

    static func recordLaunch(background: Bool) {
        record("launch pid=\(getpid()) mode=\(background ? "background" : "interactive")")
    }

    static func record(_ line: String) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = open(folder.appending(path: "events.log").path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { return }
        defer { close(file) }
        let bytes = Array((line.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)
        _ = bytes.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
    }

    static func delayServing() async {
        if options.neverServes {
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        }
        try? await Task.sleep(for: options.serveDelay)
    }

    @MainActor private static var signalSource: (any DispatchSourceSignal)?

    @MainActor static func install(settings: CommandLineSettings) {
        if options.isSilent { NSApp.setActivationPolicy(.accessory) }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { obey(settings) } }
        source.activate()
        signalSource = source
    }

    @MainActor private static func obey(_ settings: CommandLineSettings) {
        guard let folder,
              let command = try? String(contentsOf: folder.appending(path: "control"), encoding: .utf8)
        else { return }
        let words = command.split(separator: " ").map(String.init)
        switch (words.first, words.last) {
        case ("service", let value): settings.isToolEnabled = value == "on"
        case ("writing", let value): settings.allowsAdding = value == "on"
        case ("close-windows", _): NSApp.windows.filter(\.isVisible).forEach { $0.close() }
        case ("block-main", let seconds?):
            record("main thread blocked")
            Thread.sleep(forTimeInterval: Double(seconds) ?? 0)
        default: break
        }
        record("obeyed \(command)")
    }
}
#endif
