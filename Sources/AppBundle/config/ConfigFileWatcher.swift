import Common
import Foundation

// Not private: Swift 6.4.3 crashes on tests that use ConfigFilesWatcher if the type of its fields is
struct ConfigFileWatcher: ~Copyable {
    private let source: DispatchSourceFileSystemObject
    private let fd: Int32

    init?(url: URL, onChange: @escaping @MainActor () -> Void) {
        fd = unsafe open(url.path, O_EVTONLY)
        if fd < 0 { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: .main,
        )
        source.setEventHandler { MainActor.checkIsolated { onChange() } }
        source.setCancelHandler { [fd] in close(fd) }
        source.activate()
    }

    deinit {
        source.cancel()
    }
}

/// Watches the config and app-workspaces.json next to it
struct ConfigFilesWatcher: ~Copyable {
    // periphery:ignore - Never read, but keeps the watcher alive. Its deinit stops the watching
    private let configWatcher: ConfigFileWatcher?
    // periphery:ignore - Never read, but keeps the watcher alive. Its deinit stops the watching
    private let appWorkspacesWatcher: ConfigFileWatcher?

    init(configUrl: URL, onChange: @escaping @MainActor () -> Void) {
        configWatcher = ConfigFileWatcher(url: configUrl, onChange: onChange)
        let appWorkspacesUrl = appWorkspacesUrl(nextTo: configUrl)
        // A file that doesn't exist can't be watched, so watch for it to show up in its folder
        appWorkspacesWatcher = ConfigFileWatcher(url: appWorkspacesUrl, onChange: onChange)
            ?? ConfigFileWatcher(url: appWorkspacesUrl.deletingLastPathComponent()) {
                if FileManager.default.fileExists(atPath: appWorkspacesUrl.path) { onChange() }
            }
    }
}

@MainActor private var currentWatcher: ConfigFilesWatcher? = nil
@MainActor private var debounceTask: Task<Void, any Error>? = nil

private let debounceDelay: Duration = .milliseconds(200)

@MainActor func syncConfigFileWatcher() {
    currentWatcher = nil
    if !config.autoReloadConfig { return }
    currentWatcher = ConfigFilesWatcher(configUrl: configUrl) {
        debounceTask?.cancel()
        debounceTask = Task.startUnstructured {
            try await Task.sleep(for: debounceDelay)
            if let token: RunSessionGuard = .isServerEnabled {
                try await runLightSession(.configAutoReload, token) {
                    _ = await reloadConfig_nonCancellable()
                }
            }
        }
    }
}
