# Decision log

AeroSpace always records what it did and why, so a workspace jump or a focus change can be explained after it happened,
without reproducing it and without polling `aerospace`.

## Where

```
~/Library/Logs/AeroSpace/decision-log/<local start time>-pid<pid>.jsonl
```

- A new file is started when AeroSpace starts and every 16 MB. The name is the local time the file was started, so the
  file covering a moment is the last one whose name is earlier than that moment.
- Files older than 14 days are deleted, then the oldest files until the directory is under 512 MB.
- Recording is on in every build, release and debug, except `--read-only`. Unit tests record in memory only.
- Entries reach the file within milliseconds and are flushed when AeroSpace quits or dies, so the record survives a crash.

## Reading a time range

One JSON object per line. `t` is the local time with milliseconds and the UTC offset, so string comparison selects a range
(within one UTC offset):

```sh
cat ~/Library/Logs/AeroSpace/decision-log/*.jsonl |
    jq -c 'select(.t >= "2026-12-16T15:38" and .t < "2026-12-16T15:42")'
```

Only the decisions (without sessions and AX timings):

```sh
cat ~/Library/Logs/AeroSpace/decision-log/*.jsonl |
    jq -c 'select(.t >= "2026-12-16T15:38" and .t < "2026-12-16T15:42")
           | select(.kind | IN("focus", "visible-workspace", "native-focus", "state", "window-moved", "window-registered", "window-dropped"))'
```

Everything that happened in one refresh session: `jq -c 'select(.session == 1234)'`.

## Fields on every entry

| Field     | Meaning                                                                                                            |
|-----------|--------------------------------------------------------------------------------------------------------------------|
| `t`       | When it was recorded, local time                                                                                   |
| `kind`    | What happened (see below)                                                                                          |
| `session` | The refresh session it happened in. Numbers restart at 1 when AeroSpace restarts                                   |
| `cause`   | What started that session (see Causes)                                                                             |
| `command` | The AeroSpace command that was running, if any. Nested commands (callbacks) are joined with ` > `                  |
| `at`      | The code that made the decision, `file.swift:line function`, for the internal steps (see Internal steps)           |

Windows are written as `{"id": <window id>, "app": "<bundle id, or app name>"}`. Window titles are never recorded.

## Kinds

| Kind                        | Recorded when                                                                                                                                                                                                                                                                                    |
|-----------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `start`, `stop`             | AeroSpace started (version, pid, macOS) or is quitting or dying                                                                                                                                                                                                                                  |
| `focus`                     | AeroSpace's focus changed: `from` and `to` (workspace and window), `at`                                                                                                                                                                                                                          |
| `visible-workspace`         | A monitor's visible workspace changed: `monitor`, `from`, `to`, `at`                                                                                                                                                                                                                             |
| `visible-workspace-refused` | A workspace couldn't be shown on a monitor because it is assigned to another one                                                                                                                                                                                                                 |
| `state`                     | What AeroSpace believes changed since the last checkpoint: `before` and `after`, each with the focused workspace and window and every monitor with its visible workspace. Checkpoints are taken after every command and at the end of every session, so any change shows up, whatever made it |
| `native-focus`              | What macOS reported as the focused window (`frontmostApp`, `macosFocusedWindow`) and what AeroSpace did with it (`decision`), next to AeroSpace's own focus at that moment (`aerospaceFocus`). Consecutive identical reports are recorded once; once macOS and AeroSpace agree again, the next disagreement is recorded even if it repeats an earlier one |
| `native-focus-request`      | AeroSpace asked macOS to focus a window, and how (`method`)                                                                                                                                                                                                                                      |
| `native-focus-request-canceled` | A newer command replaced a focus request before it activated the window's app (its accessibility calls were slow), so the app wasn't activated: `window`                                                                                                                                  |
| `window-registered`         | AeroSpace started managing a window: the `workspace` it was put on and the `reason` for that workspace. A reason with `app-workspaces.json` in it means that the list put it there. Recorded again for a window of an app on the list that was taken for a popup at first                                                                                                                                                                                           |
| `restore`                   | At startup: whether AeroSpace restored the workspaces saved before it stopped (`focusedWorkspace`, each monitor's visible workspace, how many `windows`), or why not. After a reboot, `decision` says whether that is the layout from before the Mac started shutting down (see `mac-shutdown`), `windowsBeforeReboot` counts the saved windows, and `appsToRestore` lists for each app the workspaces its windows go back to, one for each window it had. Recorded again if it has to focus the restored workspace a second time after the startup refresh |
| `login`                     | At startup: whether AeroSpace took this start for the first one since the user logged in, and why (`decision`). `loginSession` is macOS's id of the login, unique until the Mac restarts, and `savedLoginSession` the one AeroSpace last ran in, null if a version up to 1.1.6 saved it |
| `open-at-login`             | At the first start in a login, for each app in `app-workspaces.json`: the `app`, its `workspace` and the `decision` (opening it, open already, or not installed). Recorded again for an app that macOS then couldn't open |
| `mac-shutdown`              | macOS told AeroSpace about a logout, restart or shutdown: the `notice` (`com.apple.restartInitiated` and the like when the user chose it, `com.apple.logoutContinued` when it is confirmed, `com.apple.logoutCancelled`), the `decision`, and the `focusedWorkspace` and number of `windows` in the layout saved to restore after the reboot. The first `window-dropped` of an app that macOS quit should come after `logoutContinued` |
| `window-not-registered`     | A window was seen but the app didn't answer in time; it is retried later                                                                                                                                                                                                                         |
| `window-dropped`            | AeroSpace stopped managing a window: the `workspace` it was on, whether the app had quit, `at`                                                                                                                                                                                                   |
| `window-moved`              | A window is on a different workspace (or minimized, or a popup) than at the last checkpoint                                                                                                                                                                                                      |
| `layout`                    | AeroSpace gave the tiled windows of a visible workspace other sizes or positions than last time: the `workspace`, and each of its `windows` with its `rect` (after `fullscreen` in AeroSpace's own fullscreen). A drag with the mouse is recorded once, when it ends                                  |
| `apps-timed-out`            | Apps that didn't answer when AeroSpace listed their windows; their windows are kept as they are                                                                                                                                                                                                  |
| `screens-share-a-corner`    | macOS reported more than one screen at the same top-left corner, usually for a moment while displays are reconfigured: the `screens` at each shared corner. The first screen at a corner stands for the others until macOS reports them apart. Recorded again only when the screens change     |
| `ax`                        | An accessibility call (attribute reads and writes, notification subscriptions, actions) that timed out (1 s limit) or took longer than 200 ms: `app`, `call`, `ms`, `result`. These show which apps were slow when the CPU is starved                                                                                                                              |
| `command`                   | An AeroSpace command finished: `exitCode`, `ms`. Commands from the CLI, hotkeys and callbacks are all recorded, so outside scripts polling `aerospace` show up here                                                                                                                              |
| `session`                   | A refresh session ended: `type`, `ms` (how long it took), `outcome` (`ok`, `cancelled`), and for heavy sessions `triggers` and `waitedMs` (see Sessions)                                                                                                                                         |
| `update`                    | A step of the app's updates (`dev-docs/release.md` "Updates"), named by `step`: `checked` (`current`, `latest`, and the `decision`: `download`, `up to date`, `downloaded already`, `its download isn't up yet`), `check-failed` (`why`, `offline`; a run of checks without network is recorded once), `downloaded` and `download-failed` (`version`, `why`), `restart-to-update` (the menu's button or `aerospace update`: `current` and the `plan`), `installed` (`version`, and `notes`: what the install said, such as a copy it had to leave or the Accessibility permission), `failed` (`why`) and `restarting`, just before AeroSpace quits to start the new version |
| `entries-dropped`           | The writer fell behind and dropped `count` entries                                                                                                                                                                                                                                              |

## What AeroSpace did with macOS's focused window

The `decision` of a `native-focus` entry:

| `decision` starts with                  | Meaning                                                                                                                                                                                                                         |
|-----------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `adopting`                              | macOS reports a different window than last time, so AeroSpace focused it (the `focus` entry after it)                                                                                                                           |
| `ignored: the app didn't answer in time` | The frontmost app's focused window couldn't be read within the 1 s limit. AeroSpace keeps the last reported window if it is this app's, so that the next report of it isn't taken as a change, and forgets it if it is another app's |
| `dropped: the session was canceled`     | A command canceled the session while the app answered. The answer can be older than that command, so AeroSpace doesn't use it                                                                                                  |
| `ignored: same window as the last report`, `ignored: no focused window`, `ignored: popup window`, `not adopted` | As named                                                                                                                |

## Sessions

All of AeroSpace's work happens in refresh sessions.

- A **light session** runs a command from a hotkey, the CLI or the menu bar, or handles a mouse action.
- A **heavy session** re-reads macOS's state: the focused window, every app's windows, the monitors. Triggers that arrive
  while one is pending are merged into a single heavy session. Its `session` entry lists every trigger it handled with a
  count, and `waitedMs`, how long the earliest of them waited. A long wait or a long `ms` means AeroSpace was starved.

## Causes

`cause` is the session's trigger, followed by the app or binding when known:

| Cause                                    | Meaning                                                                                                                        |
|------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------|
| `hotkeyBinding alt-3 (mode main)`        | A hotkey; the `command` field says what it ran                                                                                 |
| `socketServer: workspace 3`              | The `aerospace` CLI                                                                                                            |
| `globalObserver(<notification>) <app>`   | A macOS workspace notification, e.g. `NSWorkspaceDidActivateApplicationNotification` with the app that was activated            |
| `ax(<notification>) <app> [window <id>]` | An accessibility notification from an app, e.g. `AXFocusedWindowChanged`, `AXWindowCreated`, `AXUIElementDestroyed`, `AXMoved` |
| `globalObserverLeftMouseUp`              | A mouse click                                                                                                                  |
| `focusFollowsMouse`, `menuBarButton`, `configAutoReload`, `resetManipulatedWithMouse`, `startup` | As named                                                               |

## Internal steps

`at` names the code that made a decision that no command asked for. The ones that change focus or the visible workspace:

| `at` function                                 | Meaning                                                                                                                                      |
|-----------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------|
| `updateFocusCache(_:)`                        | AeroSpace took the window macOS reported as focused as its own focus. The `native-focus` entry just before it has the report                 |
| `garbageCollect(skipClosedWindowsCache:fileId:)` | A window went away and AeroSpace focused its workspace                                                                                    |
| `refresh()` (on `window-dropped`)             | The window was missing from its app's window list while the app answered                                                                     |
| `getVisibleWorkspaceOrCreate(parent:)`        | The monitor's visible workspace no longer existed there, so AeroSpace showed a stub (often empty) workspace                                  |
| `restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow:)` | A window that closed recently came back (e.g. after the screen was locked) and AeroSpace restored the layout from before it closed |
| `restorePersistedWorld(_:)`, `focusRestoredWorkspaceAfterStartup()` | AeroSpace started and restored the visible and focused workspaces saved before it stopped (see the `restore` entry). Windows put back on their saved workspace have a `window-registered` entry with the reason "restored after an AeroSpace restart", or "restored after a reboot" |
| A command's `run` function                    | The command named in `command`                                                                                                               |

## Explaining a size change

1. Find the `layout` entry on the workspace near the time Eli gave. Its `windows` are everything tiled there: when a
   window went to half width, the second one is what took the other half, even if it can't be seen.
2. The `window-moved` or `window-registered` entry of that second window says where it came from, and the `session`'s
   `cause` and `ax` entries say why. An app whose `AXFullScreen,AXMinimized` read timed out keeps its windows where
   they are.
3. With no `layout` entry at that time, AeroSpace didn't resize anything: the app or macOS did. The app's
   `ax(AXResized)` shows up as a session's `cause` or in its `triggers`.

## Explaining an app that opened, or didn't, at login

1. The `login` entry after the `start` entry says whether AeroSpace took that start for a login. If it didn't, it opened
   nothing.
2. The `open-at-login` entries after it say what it did about each app on the list. With none, the list was empty.
3. The `window-registered` entry of the app's first window says which workspace it went to and why.

## Explaining a jump

1. Find the `state` entry whose `after.focusedWorkspace` (or a monitor's `visibleWorkspace`) is the workspace Eli ended up
   on, near the time he gave. `before` is what AeroSpace believed before.
2. The `focus` and `visible-workspace` entries just before it, with the same `session`, say which step changed it (`at`,
   `command`).
3. The session's `cause`, and its `session` entry's `triggers`, say what started it. A `native-focus` entry with
   `adopting` means AeroSpace followed macOS; compare its `macosFocusedWindow` with `aerospaceFocus`.
4. `ax` and `session` entries around it show whether apps were slow and how long sessions took.
