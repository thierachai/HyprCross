


# CrossSwipe for OmniWM

CrossSwipe adds a cross of five workspaces to the [OmniWM](https://github.com/BarutSRB/OmniWM) window manager on macOS, with a live, interruptible slide between them.

```
        [4]
    [2] [1] [3]
        [5]
```

Swipe with four fingers or press Option + WASD. The menu bar shows five dots, with a bigger dot where you are.

## Requirements

- macOS 14 or later
- A trackpad
- [OmniWM](https://github.com/BarutSRB/OmniWM), with IPC enabled and `omniwmctl` installed (menu: *Install CLI to PATH*)
- Apple's Command Line Tools: `xcode-select --install`
- OmniWM workspaces 1 to 5, all assigned to your main display

## Install

```bash
git clone https://github.com/<your-username>/<your-repo>.git
cd <your-repo>
bash build-crossswipe-omniwm.sh
```

Make sure OmniWM is running first. The script compiles the app, installs it in `~/Applications` and starts it.

Then:

1. Allow **Accessibility** and **Screen Recording** when macOS asks.
2. Allow control of Terminal, Finder and Safari when you first use their shortcuts.
3. Choose **Start at Login** from the CrossSwipe menu bar icon.

To update, pull the latest script and run it again.

## Controls

| Input | Action |
| --- | --- |
| 4-finger swipe | Move across the cross |
| Option + A S D W | Move left, down, right, up |
| Option + Shift + A S D W | Move and take the focused window along |
| 3-finger tap | Raise all floating windows |
| Option + T | New Terminal window |
| Option + F | New Finder window |
| Option + E | New Safari window |
| Option + Q | Close the window, or quit the app if it was its only window (Finder keeps running) |

These shortcuts are global. They replace the characters Option normally types with those keys (Option + E is the accent key on many layouts).

If a swipe or move key is used on a main-display workspace outside the cross, CrossSwipe first moves that workspace's windows to the middle.

## Configuration

**Workspace numbers** (middle, left, right, up, down). Pass them on every build:

```bash
WS_CENTER=5 WS_LEFT=4 WS_RIGHT=6 WS_UP=2 WS_DOWN=8 bash build-crossswipe-omniwm.sh
```

**Everything else** is changed by editing the build script. The Swift files it generates are overwritten on each build.

| To change | Look for |
| --- | --- |
| Swipe sensitivity, animation speed, tap timing | `enum Feel` |
| Apps opened by Option + T / F / E | `launchList` |
| Moving stray windows to the middle | `gatherStrayWindows` |

## Recommended settings

- **System Settings → Trackpad:** set *Look up & data detectors* to Force Click or off, so it doesn't clash with the 3-finger tap.
- **OmniWM → Hotkeys:** unassign anything that uses the shortcuts above, such as Option + T.

## Limitations

- The slide works on the main display only.
- Only Option + Q guards against macOS jumping to another workspace after a close.
- Trackpad input uses Apple's private `MultitouchSupport` framework, so a macOS update could break it.
- OmniWM changes quickly, and a new release could change the commands CrossSwipe relies on.
- It was developed around one personal setup. Expect rough edges.

## What the script does to your Mac

| Location | Contents |
| --- | --- |
| `~/Applications/CrossSwipe.app` | The app |
| `~/CrossSwipe/` | Generated source and build files |
| `~/Library/Caches/CrossSwipe-wallpaper.jpg` | Cached wallpaper, written while running |
| Login keychain | A self-signed certificate, *CrossSwipe Local Signing*, so permissions survive rebuilds |

It also stops a running copy of CrossSwipe, and resets CrossSwipe's own privacy permissions if the app's signature changed. It does not edit your OmniWM configuration.

## Uninstall

Turn off **Start at Login** in the CrossSwipe menu, choose **Quit**, then run:

```bash
rm -rf ~/Applications/CrossSwipe.app ~/CrossSwipe ~/Library/Caches/CrossSwipe-wallpaper.jpg
tccutil reset All local.crossswipe
```

Finally, delete *CrossSwipe Local Signing* (certificate and key) in Keychain Access.

## Credits

- [OmniWM](https://github.com/BarutSRB/OmniWM), the window manager underneath
- [smooth-spaces](https://github.com/iruom/smooth-spaces), for the measured formula of the macOS Dock's slide
