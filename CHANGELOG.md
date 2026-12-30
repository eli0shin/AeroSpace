# aerospace

## 1.2.2

### Patch Changes

- [#35](https://github.com/eli0shin/AeroSpace/pull/35) [`ec7af4f`](https://github.com/eli0shin/AeroSpace/commit/ec7af4f564abe559ecf5f949c900f0d2412653bb) Thanks [@eli0shin](https://github.com/eli0shin)! - An app in `app-workspaces.json` that relaunches itself, as Horde does to update, opens on its workspace instead of the one you're on, which is where 1.2.0 put it. A second copy of an app, opened while the first keeps running, still opens where you are, as in 1.2.0. 1.2.1 had no download, so this is the first version with the fix.

## 1.2.1

### Patch Changes

- [#33](https://github.com/eli0shin/AeroSpace/pull/33) [`ba7b8b2`](https://github.com/eli0shin/AeroSpace/commit/ba7b8b258cf6ccdca84434e1b2f26dd28559ae2b) Thanks [@eli0shin](https://github.com/eli0shin)! - An app in `app-workspaces.json` that relaunches itself, as Horde does to update, opens on its workspace again instead of the one you're on.

## 1.2.0

### Minor Changes

- [#30](https://github.com/eli0shin/AeroSpace/pull/30) [`124629d`](https://github.com/eli0shin/AeroSpace/commit/124629d27021d656a072d9d129b0f26ccdd1a218) Thanks [@eli0shin](https://github.com/eli0shin)! - Apps can be assigned to workspaces in `app-workspaces.json`, next to `aerospace.toml`. AeroSpace opens each app in it once per login, without bringing it to the front, and the app's first window goes to its workspace, also after the Mac restarts. Its further windows open as before, a window you move stays where you put it, and an app you quit stays closed.

## 1.1.6

### Patch Changes

- [#28](https://github.com/eli0shin/AeroSpace/pull/28) [`84622bd`](https://github.com/eli0shin/AeroSpace/commit/84622bd883efdd51ab0cec44d3b13992a0c7db7c) Thanks [@eli0shin](https://github.com/eli0shin)! - Windows go back to their workspaces after the Mac restarts, and so do the focused and visible workspaces, as they were before macOS started quitting the apps. An app that had windows on several workspaces gets as many windows back on each as it had there, though not necessarily the same ones. This covers windows that macOS reopens within five minutes of AeroSpace starting.

## 1.1.5

### Patch Changes

- [#26](https://github.com/eli0shin/AeroSpace/pull/26) [`04a5d6d`](https://github.com/eli0shin/AeroSpace/commit/04a5d6d0d15e02795268c62ae5a9745559154592) Thanks [@eli0shin](https://github.com/eli0shin)! - A window no longer shrinks to half width and back on its own when the Mac is busy: a minimized window stays out of the layout while its app is too slow to say that it's minimized. The decision log now records every change in the sizes AeroSpace gives windows.

## 1.1.4

### Patch Changes

- [#24](https://github.com/eli0shin/AeroSpace/pull/24) [`45d650e`](https://github.com/eli0shin/AeroSpace/commit/45d650e0313027e17aa632d309eadcf03ccecf7d) Thanks [@eli0shin](https://github.com/eli0shin)! - Windows go back to their workspaces after the screen unlocks or a display reconnects, instead of all landing on the focused workspace when an on-window-detected callback runs for a window that comes back first, such as a minimized one.

## 1.1.3

### Patch Changes

- [#22](https://github.com/eli0shin/AeroSpace/pull/22) [`e4ad950`](https://github.com/eli0shin/AeroSpace/commit/e4ad9502bb5b61e1bf9f8b63d17c28df4383e87f) Thanks [@eli0shin](https://github.com/eli0shin)! - The download is built, signed and notarized on GitHub's Linux runners.

## 1.1.2

### Patch Changes

- [#16](https://github.com/eli0shin/AeroSpace/pull/16) [`46a30cd`](https://github.com/eli0shin/AeroSpace/commit/46a30cd5021db08a1b7d1325aefe2aadbd4006e8) Thanks [@eli0shin](https://github.com/eli0shin)! - Windows go back to their workspaces after AeroSpace stops while the screen is locked, and AeroSpace no longer crashes when a monitor is plugged in or unplugged and macOS briefly reports two screens in the same place.

## 1.1.1

### Patch Changes

- [#13](https://github.com/eli0shin/AeroSpace/pull/13) [`a1c45f6`](https://github.com/eli0shin/AeroSpace/commit/a1c45f6e2e3a886b50cac96165bd244e122c4345) Thanks [@eli0shin](https://github.com/eli0shin)! - A window that was tiled stays tiled after AeroSpace restarts, even when AeroSpace would float it as a dialog (borderless windows, windows without a full-screen button).

## 1.1.0

### Minor Changes

- [#10](https://github.com/eli0shin/AeroSpace/pull/10) [`f337096`](https://github.com/eli0shin/AeroSpace/commit/f33709669925fd480840304d592277635b47f5b5) Thanks [@eli0shin](https://github.com/eli0shin)! - AeroSpace updates itself from the fork's releases: it checks for a new release when it starts and every hour, downloads it in the background, and its menu bar menu says when the new version is ready, with a Restart to update button. `aerospace update` does the same from the command line. AeroSpace never restarts on its own.

## 1.0.1

### Patch Changes

- [#6](https://github.com/eli0shin/AeroSpace/pull/6) [`ff01a7b`](https://github.com/eli0shin/AeroSpace/commit/ff01a7bc05fef38c99fcf4939eceae4df81c8d46) Thanks [@eli0shin](https://github.com/eli0shin)! - AeroSpace now always keeps a record of what it did and why (workspace and focus changes with their cause, what macOS reported, slow apps) in `~/Library/Logs/AeroSpace/decision-log/`, so a workspace jump can be explained after it happens.

- [#9](https://github.com/eli0shin/AeroSpace/pull/9) [`2373805`](https://github.com/eli0shin/AeroSpace/commit/237380585c72b411f9857db4790b36fa2ba27658) Thanks [@eli0shin](https://github.com/eli0shin)! - `install.sh` links the `aerospace` shell completions for fish, bash and zsh from the app into `~/.local/share`, so tab completion keeps working once Homebrew's cask is gone. They follow the app through updates, and a completion file of your own there is left alone.

- [#4](https://github.com/eli0shin/AeroSpace/pull/4) [`66ef8ef`](https://github.com/eli0shin/AeroSpace/commit/66ef8efa3179f0f2ca5fd50dd3c30cc5edeee8aa) Thanks [@eli0shin](https://github.com/eli0shin)! - When the Mac is starved for CPU, AeroSpace no longer switches back to the workspace you just left because an app was slow to say which window is focused, and an app you just switched away from no longer comes to the front when its slow focus request finishes late.

## 1.0.0

### Major Changes

- [#5](https://github.com/eli0shin/AeroSpace/pull/5) [`2cf1db4`](https://github.com/eli0shin/AeroSpace/commit/2cf1db459c53dc29a0abce64de958683b07d3546) Thanks [@eli0shin](https://github.com/eli0shin)! - AeroSpace is released from the eli0shin/AeroSpace fork as its own version, signed with a Developer ID, notarized, and installed or updated with `install.sh`, which puts the app in `~/Applications` and links the `aerospace` command in `~/.local/bin`.
