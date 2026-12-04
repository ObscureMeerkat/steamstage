# SteamStage

A small macOS menu-bar helper that makes the Steam client behave properly with **Stage Manager**
and **Show Desktop**.

Steam draws its window from a background-style helper process (`Steam Helper`), so macOS does not
treat that window as part of the Steam app. Out of the box that means:

- Steam's window stays on screen when you switch to another app or click the desktop.
- Picking Steam from the Stage Manager strip adds it to the current stage instead of replacing it.

SteamStage fixes both without modifying or injecting anything into Steam.

## What it does

- **Hides Steam when you switch away.** When another regular app comes to the front, Steam Helper is
  hidden through the Accessibility API (the `AXHidden` attribute; `NSRunningApplication.hide()` is
  refused for background-style apps). It is shown again when Steam comes forward.
- **Stand-in window.** SteamStage keeps a plain window titled "Steam" that Stage Manager *can*
  manage. Bringing Steam forward first brings that window forward (so Stage Manager swaps stages
  normally), then Steam's real window is lined up over it and raised. Because Steam is hidden while
  you are elsewhere, the strip shows a single Steam entry.
- **Live-looking thumbnail.** With the Screen Recording permission, it takes a snapshot of Steam's
  window about once a second while Steam is in front and paints it on the stand-in, so the strip
  shows Steam's real window. Without the permission it falls back to a plain placeholder.
- **Keeps the Steam icon.** Gives `Steam Helper.app` the Steam icon (a Finder-style custom icon, the
  only change made inside Steam's folder) and reapplies it if a Steam update removes it.
- **Safety nets.** Hidden or minimised windows are restored when SteamStage quits; a circuit
  breaker turns the stand-in window off if reveals start looping; the popover has kill switches.

Controls live in a popover on the menu-bar icon (not an `NSMenu`: while Steam is in front its two
processes hand activation back and forth many times a second, which closes a normal menu).

## Requirements

- macOS 14 or later
- Xcode command line tools (`swiftc`)
- Steam installed (the launcher at `/Applications/Steam.app`)

## Build and install

```sh
./install.sh      # builds, copies to /Applications/SteamStage.app, relaunches
```

or `./build.sh` to just build into `build/SteamStage.app`.

`build.sh` signs with an `Apple Development` identity from your keychain if there is one, otherwise
ad hoc. A stable identity matters: macOS ties the permissions below to the code signature, so with
ad-hoc signing every rebuild loses them (`tccutil reset Accessibility dev.local.steamstage`, then
approve again).

To start at login, tick **Start at login** in the popover (needs the app in a permanent location
such as `/Applications`), or run `SteamStage --enable-login` once.

## Permissions

| Permission | Why |
| --- | --- |
| Accessibility | Hide/show Steam, read and set its window frame (required) |
| Screen Recording | Snapshots of Steam's window for the strip thumbnail (optional) |

Both are requested on first launch. macOS may periodically re-confirm Screen Recording.

## Troubleshooting

- Log: `~/Library/Logs/SteamStage.log`. `kill -USR1 $(pgrep -x SteamStage)` writes a dump of Steam's
  windows and the stand-in window state to it.
- If Steam ever stays hidden, click its Dock icon or use **Show Steam now** in the popover.
- Uncheck **Stand-in window for Stage Manager** to fall back to plain hide/restore.
- The popover status line says so when Steam is open but its window process can't be found (Valve
  changed something).

## Icon

`icon/AppIcon.icon` is compiled with `actool` (Xcode 26+); the output is checked in under
`icon/out/` so building does not need to redo it:

```sh
xcrun actool icon/AppIcon.icon --compile icon/out --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon \
  --output-partial-info-plist icon/out/partial.plist
```

## Caveats

- It relies on undocumented Stage Manager behaviour and on Steam's current process layout
  (`com.valvesoftware.steam` and `com.valvesoftware.steam.helper`); either could change.
- Use at your own risk. SteamStage hides and repositions another app's window and adds a custom icon
  inside Steam's own folder (`Steam Helper.app`); it never injects code into Steam.

## License

The code is released under the [MIT License](LICENSE). That covers the code only, not the artwork:

- Not affiliated with or endorsed by Valve. Steam and the Steam logo are trademarks of Valve
  Corporation. The icon files under `icon/` are derived from the Steam logo and remain Valve's; if
  you redistribute a build commercially, or just want to be safe, replace them with your own
  artwork, or delete the `icon/` folder and the app builds with the default icon. (The Steam
  icon that SteamStage puts on `Steam Helper.app` is read from your own Steam install at run
  time, not from this repository.)
