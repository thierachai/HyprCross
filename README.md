# HyprCross

## What is HyprCross?
HyprCross works with OmniWM to create a 2D workspace grid, navigated with touchpad gestures or Option + WASD. Thanks to chronic gamer hand position disorder, it feels intuitive and works one-handed.

Five workspaces in a cross shape let you rely on spatial memory: any workspace is just 1 or 2 swipes away. Put your main work in the middle for the fewest swipes.

Big thanks to OmniWM and smooth-spaces, which made this project possible.

## Why was HyprCross created?
I used to run Arch Linux with Hyprland and a custom Quickshell setup on a 13-inch Razer Book. With a small screen and many apps open, I kept getting lost in my workspaces. Linear and grid layouts both had me spending more time looking for apps than working.

Workspaces should be so simple that you don't think about them at all: you move by reflex, using spatial memory. That's why I made HyprCross.

HyprCross focuses on creating a desktop-like working experience, packed with quality-of-life features.

## What does HyprCross do
HyprCross adds a cross of five workspaces to the [OmniWM](https://github.com/BarutSRB/OmniWM) window manager on macOS, with a live, interruptible slide between them.

```
        [4]
    [2] [1] [3]
        [5]
```

Swipe with four fingers or press Option + W/A/S/D. The menu bar shows five dots, with a bigger dot where you are.

## Features
- Cross grid workspace layout
- Same swipe animation as MacOS (thanks to smooth-spaces)
- Touchpad swipe movement is 1:1 with animation.
- No unwanted sudden workspace changes. (No image flash!)
- add a 3 finger gesture without breaking the swipe gesture.
- Quickly raise lost float windows with a 3 finger tap on touchpad.


### Moving around workspaces with touchpad gestures

https://github.com/user-attachments/assets/6c528d97-db6c-4e91-90ad-bb08d9c78218

### Moving around workspaces with keyboard shortcut 

https://github.com/user-attachments/assets/b4c10cc0-5cd6-49e7-9609-b146e3d172f2

### Bring lost float windows back with 3 finger tap gesture

https://github.com/user-attachments/assets/c5b7eef3-42ff-4883-a4ad-b71658b263af

### Move window with 3 finger gesture and use shortcut to move to new workspace

https://github.com/user-attachments/assets/b1d65e30-5961-41b0-bb75-49ba56fd9fe3


*the 3 finger drag to move window gesture is a OmniWM feature, I showcase it works together with 4 finger gesture without any issue*

### The workspace indicator small and effective

https://github.com/user-attachments/assets/bc6a2361-efad-479c-be86-cc64bd05b3d1
  

## Requirements

- An Apple Silicon Mac (Intel Macs are not supported)
- A trackpad if you want the gestures (recommended)
- macOS 27 or later, as required by current OmniWM releases
- [OmniWM](https://github.com/BarutSRB/OmniWM)

## OmniWM setup

1. Install OmniWM via brew and provide permissions as required. (mandatory)
2. Setup your monitor arrangement. (mandatory)
3. Setup workspace 1-5 on Main and optionally 6 for your secondary monitor. (mandatory)
4. In mouse and trackpad settings only enable Move windows with 3 fingers. (optional)
5. In mouse and trackpad at the top go to Mouse and focus, enable: Enable focus follows mouse (optional)
6. Use layout algorithm: Dwindle (optional)
7. Go to Layout > Dwindle and turn off smart split. (optional)
8. Go to advanced > Enable IPC (mandatory)
   
In case you already had OmniWM installed make sure to unassign anything that uses the shortcuts as seen in the controls section below (example: Option + T)

## MacOS settings
1. In trackpad settings > more gestures > disable everything here (mandatory)
2. In Desktop and dock > enable Displays have separate spaces (mandatory)
3. In Desktop and dock > enable automatically hide and show the dock (optional)

## Installing HyprCross
```bash
git clone https://github.com/thierachai/hyprcross.git
cd hyprcross
bash build-hyprcross-omniwm.sh
```

Make sure OmniWM is running first. The script compiles the app, installs it in `~/Applications` and starts it.
Or start it via spotlight > HyprCross.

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
