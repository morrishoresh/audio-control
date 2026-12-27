# AudioControl

Menu-bar app for per-app audio routing and volume, and for restoring default devices.

On launch and on every wake from sleep:

- If the configured output device is connected, it becomes the default output and the sound effects output. With Target Output Volume set to a level, its volume is set to that level and unmuted; with "Don't Change" (default), volume and mute are left as they are.
- If the configured input device is connected, it becomes the default input. Target Input Volume works the same way, also defaulting to "Don't Change".

A target that is not connected is left alone. Retries for 20 s to catch Bluetooth devices that reconnect late.

The Current Output and Current Input cards show the current device with a meter of its volume; the Output Settings and Input Settings cards below them hold the target device, its volume and Auto-switch devices. Dragging the needle sets the volume; clicking elsewhere on the row lists the connected devices, and picking one makes it the current device (for output, also the sound effects output). The other direction stays as it is: for 3 s, a change to it is undone (macOS moves AirPods' input along with their output, and the other way round). With a target device set, the card's speaker or microphone icon is green when the current device is the target and yellow when it is not; a Use Target button below the name (dimmed when the target is current or not connected) that switches that card's direction to the target (with its target volume, if set), leaving the other direction as it is. A target device, or an app's Input setting, can switch it again later.

macOS makes some devices the current one as they connect (AirPods, for example, take over the output and the microphone). Auto-switch devices, under When a device connects in the Output Settings and Input Settings cards, has a switch per device (connected ones, and blocked ones that are not connected); all are on by default. The target device's switch stays on: it cannot be blocked, and choosing a blocked device as the target unblocks it. For a device switched off, macOS switching to it within 3 s of its connecting is undone: the current device goes back to the one before. The target device, and the device an app's Input setting asks for, still switch; so does a device picked in the menu.

### Per-app settings

The Apps section lists every running app that uses audio. Each app has:

- **Volume** - 0-100% slider, applied only to that app.
- **Output** - device the app's audio plays on, or System Default.
- **Input** - device made the system default input while the app is capturing, or System Default.

Volume and Output use Core Audio process taps: the app's audio is muted at the source and replayed on the chosen device at the chosen volume. Quitting AudioControl returns every app to normal. Requires the System Audio Recording permission (System Settings > Privacy & Security > Screen & System Audio Recording); without it, routed apps are silent.

Music is the exception for Volume: its slider works like Music's own volume slider, over AppleScript. While Music plays to AirPlay (which bypasses Core Audio) it sets the selected receivers' volume, otherwise Music's player volume. Receivers that ignore AirPlay volume but accept Denon/Marantz network control (TCP port 23) are set directly, with 100% at the receiver's volume limit; this needs the Local Network permission. Requires the Automation permission for Music; reset restores the volume Music had before the first change.

While Music is playing, the volume keys change Music's volume (1% per press, the same volume as its slider) instead of the system volume, and show the new level in a volume indicator at the top right of the screen, like the system one. The indicator is not shown for a receiver under network control that is also connected over Bluetooth: macOS shows its own when the receiver reports the new level. The indicator's slider can be dragged (or scrolled) to go on changing the volume with the mouse; the indicator stays while the pointer is over it. This needs the Accessibility permission (System Settings > Privacy & Security > Accessibility), which is asked for on first launch.

macOS has no per-app input selection, so Input switches the system default input while the app captures. The most recently started capture wins. When no app with an Input setting is capturing, the default input returns to Target Input Device, or to the device it was before. Apps that pick their own microphone instead of following the system default are not affected.

## Build / install

```sh
./build.sh            # builds build/AudioControl.app
./build.sh --install  # also copies it to /Applications
```

## Use

1. Open `/Applications/AudioControl.app` (speaker icon in the menu bar).
2. Current Output / Current Input: change the current device from its pop-up. Output Settings / Input Settings: under Target · set at launch and wake, pick the Device and turn on Set volume to pick a level (off = "Don't Change"); Apply Now, below these cards, applies both targets and their volumes at once; under When a device connects, Auto-switch devices sets which devices may take over as they connect.
3. Apps -> click an app -> set Volume, Output, Input.
4. Turn on Launch at Login.
5. Keyboard Shortcuts… lists the shortcuts.

The meters at the top show the volume of the current output and input devices, with a status line saying whether they are the targets. Drag a meter's needle to change that device's volume.

Logs: `log stream --predicate 'subsystem == "com.morrishoresh.AudioControl"'`

Devices without software volume (most HDMI/DisplayPort outputs) are switched to, but volume is left unchanged.

The menu-bar icon shows a warning badge when the current output or input is not the configured target.

Requires macOS 14.4 or later.
