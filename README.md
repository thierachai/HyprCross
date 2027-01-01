# HyprCross



https://github.com/user-attachments/assets/9b982b85-d7b7-4e3b-97c5-5e699b5128fd



## What is HyprCross?
HyprCross works hand in hand with OmniWM to create a 2D workspace grid which can be navigated by touchpad gestures or option + WASD. Due to chronic gamer hand position disorder this feels intuitive and can be done with 1 hand.
Due to the cross layout of 5 workspaces you can use spatial memory and consistent habits to instantly move to the correct workspace. Workspace travel always takes 1 or 2 swipes, thats the benefit of a cross shape. To get the least swipes place your main work in the middle workspace.
This project would not be possible without OmniWM and smooth-spaces, big thanks.

## Why is HyprCross created?
I used to work on linux arch with hyprland with custom quickshell on a 13 inch razerbook. Due to the small screen and having many applications open at the same time I noticed that I got lost in the workspaces. 
When I used Linear or grid layout workspaces they both made me spend too much time looking for my application instead of actually working.
Workspaces should be so simple that you spend 0% thinking about it and instantly start moving toward the workspace by reflex (spatial memory), that's why HyprCross is created.
I was planning on getting a M1 macbook simply to run arch with hyprland but then I saw those compromises and this time it was too much so I started thinking, why all this effort, if I can recreate my arch experience on Mac then I get all these extra's I do love about mac like keychain, trackpad, speakers, battery life, etc.. So here we are.

## What does HyprCross do
HyprCross adds a cross of five workspaces to the [OmniWM](https://github.com/BarutSRB/OmniWM) window manager on macOS, with a live, interruptible slide between them.

```
        [4]
    [2] [1] [3]
        [5]
```

Swipe with four fingers or press Option + W/A/S/D. The menu bar shows five dots, with a bigger dot where you are.
<img width="39" height="29" alt="image" src="https://github.com/user-attachments/assets/e47061f7-9e22-4945-aec8-13483d1f65c5" />


## Requirements

- An Apple Silicon Mac (Intel Macs are not supported)
- A trackpad if you want the gestures (recommended)
- macOS 27 or later, as required by current OmniWM releases
- [OmniWM](https://github.com/BarutSRB/OmniWM)

## OmniWM setup

1. Install OmniWM via brew and provide permissions as required.
2. Setup your monitor arrangement
3. Setup workspace 1-5 on Main and optionally 6 for your secondary monitor.
4. In mouse and trackpad settings only enable Move windows with 3 fingers
5. In mouse and trackpad at the top go to Mouse and focus, enable: Enable focus follows mouse
6. Use layout algorithm: Dwindle
7. Go to Layout > Dwindle and turn off smart split.
8. Go to advanced > Enable IPC
   
In case you already had OmniWM installed make sure to unassign anything that uses the shortcuts as seen in the controls section below (example: Option + T)

## MacOS settings
1. In trackpad settings > more gestures > disable everything here
2. In Desktop and dock > enable Displays have separate spaces
3. In Desktop and dock > enable automatically hide and show the dock

## Installing HyprCross
```bash
git clone https://github.com/thierachai/hyprcross.git
cd hyprcross
bash build-hyprcross-omniwm.sh
```

Make sure OmniWM is running first. The script compiles the app, installs it in `~/Applications` and starts it.

Then:

1. A pop up for access request for Screen & System Audio Recording will appear > allow it.
2. Also in Privacy and security > System and app protection override > add Hyprcross and override all.
3. Allow control of Terminal, Finder and Safari when you first use their shortcuts. (1 time only)
4. Choose **Start at Login** from the HyprCross menu bar icon.

To update, pull the latest script and run it again.

## Why Hyprcross needs these permissions

| Permission | Why HyprCross needs it |
| --- | --- |
| System & App Protection Override (on macOS 27.0–27.2: Device Control and Data Access) | Controls other apps' windows and blocks scrolling during swipes |
| Screen & System Audio Recording | Takes the window pictures for the slide animation |

## Controls

| Input | Action |
| --- | --- |
| 4-finger swipe | Move across the cross |
| Option + A S D W | Move left, down, right, up |
| Option + Shift + A S D W | Move and take the focused window along |
| 3-finger tap | Raise all floating windows |
| 3-finger drag | focused window move (OmniWM feature)|
| Option + T | New Terminal window |
| Option + F | New Finder window |
| Option + E | New Safari window |
| Option + Q | Close the window, or quit the app if it was its only window (Finder keeps running) |

## Configuration (optional)

**Workspace numbers** (middle, left, right, up, down). Pass them on every build:

```bash
WS_CENTER=5 WS_LEFT=4 WS_RIGHT=6 WS_UP=2 WS_DOWN=8 bash build-hyprcross-omniwm.sh
```

**Everything else** is changed by editing the build script. The Swift files it generates are overwritten on each build.

| To change | Look for |
| --- | --- |
| Swipe sensitivity, animation speed, tap timing | `enum Feel` |
| Apps opened by Option + T / F / E | `launchList` |
| Moving stray windows to the middle | `gatherStrayWindows` |

## What the script does to your Mac

| Location | Contents |
| --- | --- |
| `~/Applications/HyprCross.app` | The app |
| `~/HyprCross/` | Generated source and build files |
| `~/Library/Caches/HyprCross-wallpaper.jpg` | Cached wallpaper, written while running |
| Login keychain | A self-signed certificate, *HyprCross Local Signing*, so permissions survive rebuilds |

It also stops a running copy of HyprCross, and resets HyprCross's own privacy permissions if the app's signature changed. It does not edit your OmniWM configuration.

## Uninstall

Turn off **Start at Login** in the HyprCross menu, choose **Quit**, then run:

```bash
rm -rf ~/Applications/HyprCross.app ~/HyprCross ~/Library/Caches/HyprCross-wallpaper.jpg
tccutil reset All local.hyprcross
```

Finally, delete *HyprCross Local Signing* (certificate and key) in Keychain Access.

## Credits

- [OmniWM](https://github.com/BarutSRB/OmniWM), the window manager underneath
- [smooth-spaces](https://github.com/iruom/smooth-spaces), for the measured motion of the native macOS desktop swipe.
