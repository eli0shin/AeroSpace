import AppKit
import Common

final class MacWindow: Window {
    let macApp: MacApp
    private var prevUnhiddenProportionalPositionInsideWorkspaceRect: Point?

    @MainActor private init(
        _ id: OpaqueWindowId,
        _ actor: MacApp,
        lastFloatingSize: CGSize?,
        parent: NonLeafTreeNodeObject,
        adaptiveWeight: CGFloat,
        index: Int,
    ) {
        self.macApp = actor
        super.init(id: id, actor, lastFloatingSize: lastFloatingSize, parent: parent, adaptiveWeight: adaptiveWeight, index: index)
    }

    @MainActor static var allWindowsMap: [OpaqueWindowId: MacWindow] = [:]
    @MainActor static var allWindows: [MacWindow] { Array(allWindowsMap.values) }

    @MainActor
    @discardableResult
    static func getOrRegister(windowId: OpaqueWindowId, macApp: MacApp) async throws -> MacWindow? {
        if let existing = allWindowsMap[windowId] { return existing }
        let rect = try await macApp.getAxRect(windowId, .cancellable)
        let nativeWindowId = macApp.nativeWindowId(of: windowId)
        let restored = windowToRestore(pid: macApp.pid, windowId: nativeWindowId, appBundleId: macApp.rawAppBundleId)
        let placement = try await unbindAndGetBindingDataForNewWindow(
            windowId,
            macApp,
            // Resolved after the AX requests: a workspace looked up before them could be garbage collected meanwhile, and
            // another window of the app could take the same place
            {
                if let place = knownPlace(windowId: windowId, macApp) { return NewWindowPlace(place) }
                return NewWindowPlace(
                    workspace: isStartup
                        ? (rect?.center.monitorApproximation ?? mainMonitorInfo).visibleWorkspace
                        : globalFocus.workspace,
                )
            },
            window: nil,
            .cancellable,
        )
        guard let (data, place) = placement.valueOrNilIfTimeout else {
            recordDecision("window-not-registered", [
                "window": decisionLogWindowValue(windowId, macApp),
                "reason": "the app didn't answer in time while AeroSpace was classifying the window; retried on a later refresh",
            ])
            return nil
        }

        // atomic synchronous section
        if let existing = allWindowsMap[windowId] { return existing }
        let window = MacWindow(windowId, macApp, lastFloatingSize: rect?.size, parent: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        allWindowsMap[windowId] = window
        if let restored { markWindowRestored(restored) }
        // A popup has no place. It isn't on a workspace, so it wasn't saved either
        if let place {
            markWindowRegistered(windowId, macApp, place.known)
        }

        try await debugWindowsIfRecording(window, .cancellable)
        // A window restored with its saved layout isn't new: on-window-detected already ran for it, and the layout stands in for
        // what the callback did. The windows of an app that had floating and tiled windows before a reboot have no saved
        // layout, so the callback runs for them and the user's rules decide again
        let isRestored = restored != nil || place?.known?.isFloating != nil
        let isRestoredFromClosedWindowsCache = !isRestored && place?.known?.reason != .firstWindowOfAppOnList
            ? try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window)
            : false
        recordDecision("window-registered", [
            "window": window.decisionLogValue,
            "workspace": .string(window.decisionLogPlacement),
            "reason": .string(
                restored != nil
                    ? KnownPlace.Reason.aeroSpaceRestarted.decisionLogDescription
                    : isRestoredFromClosedWindowsCache
                        ? "the window was closed recently: AeroSpace restored the layout from before it closed"
                        : place?.known?.reason.decisionLogDescription
                            ?? (isStartup
                                ? "startup: the visible workspace of the monitor the window is on"
                                : "new window: the focused workspace"),
            ),
        ])
        if !isRestored && !isRestoredFromClosedWindowsCache {
            await runOnWindowDetected(ifConventional: window)
        }
        return window
    }

    // var description: String {
    //     let description = [
    //         ("title", title),
    //         ("role", axWindow.get(Ax.roleAttr)),
    //         ("subrole", axWindow.get(Ax.subroleAttr)),
    //         ("identifier", axWindow.get(Ax.identifierAttr)),
    //         ("modal", axWindow.get(Ax.modalAttr).map { String($0) } ?? ""),
    //         ("windowId", String(windowId)),
    //     ].map { "\($0.0): '\(String(describing: $0.1))'" }.joined(separator: ", ")
    //     return "Window(\(description))"
    // }

    func isWindowHeuristic(_ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { // todo cache
        try await macApp.isWindowHeuristic(windowId, windowLevel, cm)
    }

    func isDialogHeuristic(_ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { // todo cache
        try await macApp.isDialogHeuristic(windowId, windowLevel, cm)
    }

    func dumpAxInfo(_ cm: CancellationMode) async throws -> [String: Json] {
        try await macApp.dumpWindowAxInfo(windowId: windowId, cm)
    }

    @MainActor func getWindowLevel(_ cm: CancellationMode) async throws -> MacOsWindowLevel? {
        try await macApp.getWindowLevel(windowId, cm)
    }

    func setNativeFullscreen(_ value: Bool) {
        macApp.setNativeFullscreen(windowId, value)
    }

    func setNativeMinimized(_ value: Bool) {
        macApp.setNativeMinimized(windowId, value)
    }

    // skipClosedWindowsCache is an optimization when it's definitely not necessary to cache closed window.
    //                        If you are unsure, it's better to pass `false`
    @MainActor
    func garbageCollect(skipClosedWindowsCache: Bool, fileId: MyFileId = #myFileId) {
        if MacWindow.allWindowsMap.removeValue(forKey: windowId) == nil {
            return
        }
        recordDecision("window-dropped", [
            "window": decisionLogValue,
            "workspace": .string(decisionLogPlacement),
            "appTerminated": .bool(macApp.nsApp.isTerminated),
        ], at: fileId)
        if !skipClosedWindowsCache {
            cacheClosedWindowIfNeeded()
        }
        if !macApp.nsApp.isTerminated {
            rememberDroppedWindowOfRunningApp(self, isInClosedWindowsCache: !skipClosedWindowsCache)
        }
        let parent = unbindFromParent().parent
        let deadWindowWorkspace = parent.nodeWorkspace
        let focus = globalFocus
        if let deadWindowWorkspace, deadWindowWorkspace == focus.workspace ||
            deadWindowWorkspace == prevFocusedWorkspace && prevFocusedWorkspaceDate.distance(to: .now) < 1
        {
            switch parent.cases {
                case .tilingContainer, .floatingWindowsContainer, .macosHiddenAppsWindowsContainer, .macosFullscreenWindowsContainer:
                    let deadWindowFocus = deadWindowWorkspace.toLiveFocus()
                    _ = setFocus(to: deadWindowFocus)
                    // Guard against "Apple Reminders popup" bug: https://github.com/nikitabobko/AeroSpace/issues/201
                    if focus.windowOrNil?.app.pid != app.pid {
                        // Force focus to fix macOS annoyance with focused apps without windows.
                        //   https://github.com/nikitabobko/AeroSpace/issues/65
                        deadWindowFocus.windowOrNil?.nativeFocus()
                    }
                case .macosPopupWindowsContainer, // Don't switch back on popup destruction
                     .workspace, // Workspace is invalid parent for windows
                     .monitor, // Monitor is invalid parent for windows
                     .workspacesContainer, // WorkspacesContainer is invalid parent for windows
                     .macosMinimizedWindowsContainer: // Don't switch back on minimized windows destruction
                    break
            }
        }
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { try await macApp.getAxTitle(windowId, cm) ?? "" }

    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { try await macApp.isMacosNativeFullscreen(windowId, cm) == true }
    override func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool { try await macApp.isMacosNativeMinimized(windowId, cm) == true }
    override func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> ResOrTimeout<MacosWindowNativeState> {
        try await macApp.getMacosWindowNativeState(windowId, cm)
    }

    @MainActor override func nativeFocus() {
        macApp.nativeFocus(windowId)
    }

    override func closeAxWindow() {
        garbageCollect(skipClosedWindowsCache: true)
        macApp.closeAndUnregisterAxWindow(windowId)
    }

    // todo it's part of the window layout and should be moved to layoutRecursive.swift
    @MainActor
    func hideInCorner(_ corner: OptimalHideCorner) async throws {
        guard let nodeMonitorInfo else { return }
        // Don't accidentally override prevUnhiddenEmulationPosition in case of subsequent `hideInCorner` calls
        if !isHiddenInCorner {
            guard let windowRect = try await getAxRect(.cancellable) else { return }
            noAwait {
                // Check for isHiddenInCorner for the second time because of the suspension point above
                if isHiddenInCorner { return }
                let topLeftCorner = windowRect.topLeftCorner
                let monitorRect = windowRect.center.monitorApproximation.rect // Similar to layoutFloatingWindow. Non idempotent
                let absolutePoint = topLeftCorner - monitorRect.topLeftCorner
                prevUnhiddenProportionalPositionInsideWorkspaceRect =
                    Point(x: absolutePoint.x / monitorRect.width, y: absolutePoint.y / monitorRect.height)
                if isFloating {
                    lastFloatingSize = windowRect.size
                }
            }
        }
        let p: Point
        switch corner {
            case .bottomLeftCorner:
                guard let s = try await getAxSize(.cancellable) else { fallthrough }
                // Zoom will jump off if you do one pixel offset https://github.com/nikitabobko/AeroSpace/issues/527
                // todo this ad hoc won't be necessary once I implement optimization suggested by Zalim
                let onePixelOffset = macApp.appId == .zoom ? .zero : Point(x: 1, y: -1)
                p = nodeMonitorInfo.visibleRect.bottomLeftCorner + onePixelOffset + Point(x: -s.width, y: 0)
            case .bottomRightCorner:
                // Zoom will jump off if you do one pixel offset https://github.com/nikitabobko/AeroSpace/issues/527
                // todo this ad hoc won't be necessary once I implement optimization suggested by Zalim
                let onePixelOffset = macApp.appId == .zoom ? .zero : Point(x: 1, y: 1)
                p = nodeMonitorInfo.visibleRect.bottomRightCorner - onePixelOffset
        }
        setAxFrame(p, nil)
    }

    @MainActor
    func unhideFromCorner() {
        guard let prevUnhiddenProportionalPositionInsideWorkspaceRect else { return }
        guard let nodeWorkspace else { return } // hiding only makes sense for workspace windows
        guard let parent else { return }

        switch getChildParentRelation(child: self, parent: parent) {
            // Just a small optimization to avoid unnecessary AX calls for non floating windows
            // Tiling windows should be unhidden with layoutRecursive anyway
            case .floatingWindow:
                let workspaceRect = nodeWorkspace.workspaceMonitorInfo.rect
                var newX = workspaceRect.topLeftX + workspaceRect.width * prevUnhiddenProportionalPositionInsideWorkspaceRect.x
                var newY = workspaceRect.topLeftY + workspaceRect.height * prevUnhiddenProportionalPositionInsideWorkspaceRect.y
                // todo we probably should replace lastFloatingSize with proper floating window sizing
                // https://github.com/nikitabobko/AeroSpace/issues/1519
                let windowWidth = lastFloatingSize?.width ?? 0
                let windowHeight = lastFloatingSize?.height ?? 0
                newX = newX.coerce(in: workspaceRect.minX ... max(workspaceRect.minX, workspaceRect.maxX - windowWidth))
                newY = newY.coerce(in: workspaceRect.minY ... max(workspaceRect.minY, workspaceRect.maxY - windowHeight))

                setAxFrame(Point(x: newX, y: newY), nil)
            case .macosNativeFullscreenWindow, .macosNativeHiddenAppWindow, .macosNativeMinimizedWindow,
                 .macosPopupWindow, .tiling, .rootTilingContainer, .shimContainerRelation: break
        }

        self.prevUnhiddenProportionalPositionInsideWorkspaceRect = nil
    }

    override var isHiddenInCorner: Bool {
        prevUnhiddenProportionalPositionInsideWorkspaceRect != nil
    }

    override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        try await macApp.getAxSize(windowId, cm)
    }

    override func setAxFrame(_ topLeft: Point?, _ size: CGSize?) {
        macApp.setAxFrame(windowId, topLeft, size)
    }

    override func getAxRect(_ cm: CancellationMode) async throws -> Rect? {
        try await macApp.getAxRect(windowId, cm)
    }
}

extension Window {
    @MainActor
    func relayoutWindow(on workspace: Workspace, _ cm: CancellationMode, forceTile: Bool = false) async throws -> ResOrTimeout<Void> {
        let data: ResOrTimeout<BindingData> = forceTile
            ? .res(unbindAndGetBindingDataForNewTilingWindow(workspace, window: self))
            : try await unbindAndGetBindingDataForNewWindow(
                self.asMacWindow().windowId,
                self.asMacWindow().macApp,
                { NewWindowPlace(workspace: workspace) },
                window: self,
                cm,
            ).map(\.data)
        guard let data = data.valueOrNilIfTimeout else { return .timeout }
        bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        return .res(())
    }
}

private struct NewWindowPlace {
    let workspace: Workspace
    /// nil if the window is just a new one
    let known: KnownPlace?

    init(workspace: Workspace) {
        self.workspace = workspace
        self.known = nil
    }

    @MainActor init(_ known: KnownPlace) {
        self.workspace = Workspace.get(byName: known.workspace)
        self.known = known
    }
}

@MainActor private func knownPlace(windowId: OpaqueWindowId, _ macApp: MacApp) -> KnownPlace? {
    knownPlace(
        windowId: windowId,
        pid: macApp.pid,
        nativeWindowId: macApp.nativeWindowId(of: windowId),
        appBundleId: macApp.rawAppBundleId,
        isStartup: isStartup,
    )
}

@MainActor private func markWindowRegistered(_ windowId: OpaqueWindowId, _ macApp: MacApp, _ place: KnownPlace?) {
    markWindowRegisteredAfterReboot(windowId, appBundleId: macApp.rawAppBundleId, tookPlace: place?.takesPlaceAfterReboot == true)
    markWindowInSight(windowId, pid: macApp.pid, nativeWindowId: macApp.nativeWindowId(of: windowId), place)
}

extension MacWindow {
    /// A window can look like a popup when it opens, and only later turn out to be a window.
    /// nil if its app isn't in app-workspaces.json: the window then goes to the focused workspace
    @MainActor func placeOfFormerPopup() -> KnownPlace? {
        guard let appBundleId = macApp.rawAppBundleId, config.appWorkspaces[appBundleId] != nil else { return nil }
        return knownPlace(windowId: windowId, macApp)
    }

    @MainActor func markFormerPopupPlaced(_ place: KnownPlace) {
        markWindowRegistered(windowId, macApp, place)
        recordDecision("window-registered", [
            "window": decisionLogValue,
            "workspace": .string(decisionLogPlacement),
            "reason": .string("it was taken for a popup until now. \(place.reason.decisionLogDescription)"),
        ])
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
/// The returned place is nil for a popup, which isn't on a workspace
@MainActor
private func unbindAndGetBindingDataForNewWindow(
    _ windowId: OpaqueWindowId,
    _ macApp: MacApp,
    _ getPlace: @MainActor () -> NewWindowPlace,
    window: Window?,
    _ cm: CancellationMode,
) async throws -> ResOrTimeout<(data: BindingData, place: NewWindowPlace?)> {
    let windowLevel = try await macApp.getWindowLevel(windowId, cm)
    return try await macApp.getAxUiElementWindowType(windowId, windowLevel, cm).map { windowType in
        lazy var place = getPlace()
        return switch newWindowPlacement(windowType, restoredIsFloating: place.known?.isFloating) {
            case .popup:
                (BindingData(parent: macosPopupWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST), nil)
            case .floating:
                (BindingData(parent: place.workspace.floatingWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST), place)
            case .tiling:
                (unbindAndGetBindingDataForNewTilingWindow(place.workspace, window: window), place)
        }
    }
}

enum NewWindowPlacement: Equatable {
    case popup, floating, tiling
}

/// A window restored after an AeroSpace restart goes back to the layout it had before the restart, because
/// on-window-detected doesn't run for it again. Otherwise a dialog that an on-window-detected callback tiled
/// would float after every restart.
func newWindowPlacement(_ windowType: AxUiElementWindowType, restoredIsFloating: @autoclosure () -> Bool?) -> NewWindowPlacement {
    switch windowType {
        case .popup: .popup
        case .dialog, .window:
            if let restoredIsFloating = restoredIsFloating() {
                restoredIsFloating ? .floating : .tiling
            } else {
                windowType == .dialog ? .floating : .tiling
            }
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
@MainActor
private func unbindAndGetBindingDataForNewTilingWindow(_ workspace: Workspace, window: Window?) -> BindingData {
    window?.unbindFromParent() // It's important to unbind to get correct data from below
    if let (tilingParent, index) = workspace.mostRecentWindowRecursive?.nearestAliveTilingParent() {
        return BindingData(parent: tilingParent, adaptiveWeight: WEIGHT_AUTO, index: index + 1)
    } else {
        return BindingData(
            parent: workspace.rootTilingContainer,
            adaptiveWeight: WEIGHT_AUTO,
            index: INDEX_BIND_LAST,
        )
    }
}

@MainActor
func runOnWindowDetected(ifConventional window: Window) async {
    await keepingClosedWindowsCache { await runOnWindowDetectedCallbacks(ifConventional: window) }
}

@MainActor
private func runOnWindowDetectedCallbacks(ifConventional window: Window) async {
    switch window.windowParentCases {
        case .tilingContainer, .floatingWindowsContainer, .macosMinimizedWindowsContainer,
             .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
            let layout = global_layoutForNextDetectedWindow
            global_layoutForNextDetectedWindow = nil
            defer {
                if let layout {
                    await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [layout]))
                        .run(.defaultEnv.withWindowId(window.windowId), .emptyStdin)
                }
            }
            if let layout {
                await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [layout]))
                    .run(.defaultEnv.withWindowId(window.windowId), .emptyStdin)
            }
            _ = await onWindowDetected(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, window)
        case .macosPopupWindowsContainer, nil:
            break
    }
}

@MainActor
func onWindowDetected(_ env: CmdEnv, _ io: CmdIo, _ window: Window) async -> Int32ExitCode {
    broadcastEvent(.windowDetected(
        windowId: window.windowId,
        workspace: window.nodeWorkspace?.name,
        appBundleId: window.app.rawAppBundleId,
        appName: window.app.name,
    ))
    var lastExitCode = Int32ExitCode.succ
    for callback in config.onWindowDetected where await callback.matches(window) {
        lastExitCode = await callback.run.run(env.withWindowId(window.windowId), io)
        if !callback.checkFurtherCallbacks {
            return lastExitCode
        }
    }
    return lastExitCode
}

extension WindowDetectedCallback {
    @MainActor
    func matches(_ window: Window) async -> Bool {
        switch self.matcher {
            case .legacy(let matcher):
                if let startupMatcher = matcher.duringAeroSpaceStartup, startupMatcher != isStartup {
                    return false
                }
                if let regex = matcher.windowTitleRegexSubstring, (try? await window.getTitle(.nonCancellable))?.contains(caseInsensitiveRegex: regex) != true {
                    return false
                }
                if let appId = matcher.appId, appId != window.app.rawAppBundleId {
                    return false
                }
                if let regex = matcher.appNameRegexSubstring, !(window.app.name ?? "").contains(caseInsensitiveRegex: regex) {
                    return false
                }
                if let workspace = matcher.workspace, workspace != window.nodeWorkspace?.name {
                    return false
                }
                return true
            case .command(let command):
                return await command.run(.defaultEnv.withWindowId(window.windowId), .emptyStdin).exitCode.rawValue == 0
        }
    }
}
