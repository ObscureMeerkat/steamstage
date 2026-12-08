# SteamStage

A small macOS menu-bar helper that makes the Steam client behave properly with **Stage Manager**
and **Show Desktop**.

Steam draws its window from a background-style helper process (`Steam Helper`), so macOS does not
treat that window as part of the Steam app. Out of the box that means:

- Steam's window stays on screen when you switch to another app or click the desktop.
- Picking Steam from the Stage Manager strip adds it to the current stage instead of replacing it.

SteamStage fixes both, without injecting anything into Steam or changing its code.

> **Screen Recording is optional.** SteamStage works without it. It is only used by the "Live
> preview" option, which is off unless you turn it on. See
> [Privacy and permissions](#privacy-and-permissions).

## What it does

- **Hides Steam when you switch away.** When another regular app comes to the front (or you click
  the desktop), Steam Helper is hidden through the Accessibility API (the `AXHidden` attribute;
  `NSRunningApplication.hide()` is refused for background-style apps). It is shown again when Steam
  comes forward.
- **Stage Manager mode** (the default; "Stage Manager mode" in the popover). SteamStage keeps a plain
  window titled "Steam" that Stage Manager *can* manage, so Steam gets a stage of its own: it shows
  in the strip and picking it replaces the current stage instead of joining it. Bringing Steam
  forward first brings that window forward, then Steam's real window is lined up over it and
  raised. The catch: Stage Manager only gives a window its own stage if its app is a regular app,
  so while the stand-in exists SteamStage shows a Dock icon (it goes away when Steam quits). Marking
  the window as a primary Stage Manager window in a background app does not work around this; the
  window just stays on screen over the current stage.
- **Hide-only mode** (untick "Stage Manager mode"). SteamStage stays a hidden background app with no
  Dock icon or Cmd+Tab entry, and Steam still hides when you leave. But Steam has no stage or strip
  entry: bringing it back from the Dock or Cmd+Tab just overlays it on whatever you are in.
- **A thumbnail in the strip** (Stage Manager mode), in one of two styles:
  - *Game art* (the default): the artwork and logo of the installed game you played last, read from
    files Steam already keeps on your Mac. No extra permission.
  - *Live preview* (tick it in the popover): pictures of Steam's own window, so the strip shows what
    you were looking at. Needs the Screen Recording permission.
- **Open and close with Steam** (optional). SteamStage opens when Steam starts and quits about 20
  seconds after Steam does (the delay covers Steam restarting itself to update). See below.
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

## Starting up

Pick one in the popover (both need the app in a permanent location such as `/Applications`):

- **Open and close with Steam.** Installs a per-user launch agent,
  `~/Library/LaunchAgents/dev.local.steamstage.follow-steam.plist`, that watches Steam's
  `logs/bootstrap_log.txt` and, when Steam has just started, opens SteamStage. Nothing of SteamStage
  stays running while Steam is closed. Also available as `SteamStage --follow-steam`.
- **Start at login.** SteamStage runs all the time. Also available as `SteamStage --enable-login`.

Before deleting the app, untick **Open and close with Steam** so the launch agent is removed.

## Privacy and permissions

| Permission | Needed? | What SteamStage does with it |
| --- | --- | --- |
| Accessibility | Required | Hides and shows Steam; reads and sets its window's position and size, and reads its title. Asked for on first launch. |
| Screen Recording | Optional | Only for **Live preview**: still pictures of Steam's window. |

SteamStage has no networking code. Nothing it reads or captures leaves your Mac.

### Why "Screen Recording"?

macOS has a single permission for every way of looking at another app's window, from one still
picture to video of the whole screen. The name and the system prompt are therefore much broader
than what SteamStage does.

**With Live preview off (the default),** SteamStage does not ask for the permission and captures
nothing.

**With Live preview on:**

- It takes still pictures, not video or audio, of **one window: Steam's largest**. To find that
  window it asks macOS for the list of on-screen windows and picks Steam's.
- It does so about once a second, **only while Steam is the app in front**.
- Only the latest picture is kept, in memory, to draw on the stand-in window. It is dropped when
  Steam quits or you untick Live preview.
- No picture is ever written to disk.

The permission itself would let an app capture anything on screen, so granting it means trusting
that app. You can check this one: the capture is a single short function, `captureSteamSnapshot()`
in [`main.swift`](main.swift), and you build the app yourself. To withdraw the permission, use
System Settings, Privacy & Security, Screen Recording (called "Screen & System Audio Recording" on
newer macOS). macOS may ask you to re-confirm it from time to time.

### Files it reads and writes

- **For the game art card** it reads each installed game's record (`steamapps/appmanifest_*.acf`)
  for the last-played time, Steam's list of library folders, and pictures from
  `appcache/librarycache`. It does not open your Steam account's config files. Libraries on external
  drives or in Desktop, Documents or Downloads are skipped, so macOS never has to prompt for them.
- **It writes** its settings; a log at `~/Library/Logs/SteamStage.log` (what it did, Steam's window
  titles and sizes, and the name of the app in front at those moments; never pictures); a small
  `SteamStage.steam-session` marker next to it; the launch agent if you tick Open and close with
  Steam; and the icon on `Steam Helper.app`.

## Troubleshooting

- Log: `~/Library/Logs/SteamStage.log`. `kill -USR1 $(pgrep -x SteamStage)` writes a dump of Steam's
  windows and the stand-in window state to it.
- If Steam ever stays hidden, click its Dock icon or use **Show Steam now** in the popover.
- Tick or untick **Stage Manager mode** in the popover to switch between stage-replacing (with a
  Dock icon) and hide-only (no Dock icon).
- A plain card with the Steam icon in the strip means no installed game has a last-played time and
  cached art yet.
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

- It relies on undocumented Stage Manager behaviour, on Steam's current process layout
  (`com.valvesoftware.steam` and `com.valvesoftware.steam.helper`) and, for the game art, on how
  Steam lays out its files; any of these could change.
- Use at your own risk. SteamStage hides and repositions another app's window and adds a custom icon
  inside Steam's own folder (`Steam Helper.app`); it never injects code into Steam.

## License

The code is released under the [MIT License](LICENSE). That covers the code only, not the artwork:

- Not affiliated with or endorsed by Valve. Steam and the Steam logo are trademarks of Valve
  Corporation. The icon files under `icon/` are derived from the Steam logo and remain Valve's; if
  you redistribute a build commercially, or just want to be safe, replace them with your own
  artwork, or delete the `icon/` folder and the app builds with the default icon. (The Steam
  icon that SteamStage puts on `Steam Helper.app`, and the game art on the card, are read from your
  own Steam install at run time, not from this repository.)
