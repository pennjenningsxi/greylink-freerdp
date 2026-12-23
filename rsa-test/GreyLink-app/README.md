# GreyLink

**One App. Every connection.**

Current build: **1.0 (29)**. See [CHANGELOG.md](CHANGELOG.md) for the build history and how to bump the build number.

GreyLink is a universal SwiftUI app for iPhone, the foldable **iPhone Duo** and iPad. It opens SSH terminal sessions, transfers files with SCP and runs RDP (Remote Desktop) sessions itself, from saved connection profiles.

Copyright © 2026 GreyXI LLC. All rights reserved. Bundled third-party components (SwiftNIO SSH, FreeRDP, OpenSSL, SwiftTerm and others) remain under their own licenses; see *Settings › About › Acknowledgements*.

## Features

| Area | What you get |
|---|---|
| **SSH** | Full xterm-256color terminal (SwiftTerm) with a PTY. Resizes live when you fold or unfold the iPhone Duo, rotate, or use iPad multitasking. Ctrl/Esc shortcuts, adjustable text size, hardware-keyboard support. |
| **SCP** | **Two-pane screen:** server files on top, files on this device below, and a transfer bar between them. Select items on either side, then tap **↓ Download** (into the open local folder) or **↑ Upload** (into the open server folder). Drag the bar to resize the panes. The device pane always uses your **Downloads** folder (GreyLink's private folder is never used). iOS requires you to approve it once, so the system folder picker opens automatically the first time, aimed at iCloud Drive › Downloads, and GreyLink remembers it. You can change it in *Settings › File Transfers*. While files transfer, the middle bar shows a **live progress card**: percentage, amount transferred (e.g. 12.4 MB of 48 MB), speed, time left and *item 2 of 5*. When the transfer finishes, the card stays up with the final stats (size, files, time, average speed, plus Open / Share / Save) until you tap **Close**. Selecting several files transfers them as **one batch** with combined progress. Both panes have tappable paths, sizes and dates, New Folder, Rename and Delete. Swipe a row to transfer just that item. You can also upload from Photos or the Files picker, or drag and drop onto the server pane. Folders transfer recursively. A name clash asks Replace / Keep Both / Skip. A transfers panel offers cancel, and each finished download offers Open, Share and Save to Files. |
| **Keepalive** | SSH and SCP sessions send a keepalive every 30 s by default (Edit Connection › Keepalive), like OpenSSH's `ServerAliveInterval`, plus TCP keepalive. Three unanswered in a row marks the session disconnected so you can reconnect. Runs while GreyLink is open. |
| **Colors** | Each SSH connection has its own terminal colors (Edit Connection › Colors): ready-made themes or custom background, text and cursor, with a live preview and a contrast warning. Open sessions update when you save. |
| **Macros** | Each SSH connection stores three macros (Edit Connection › Macros): text that can be pasted into its sessions from any Paste menu (Session › Text, the hold menu, the selection menu, Select Text). End a macro with a new line to run it as a command. Five named **global macros** (Settings › Global Macros) follow the host's macros in every paste menu, shown by name only. |
| **iCloud sync** | Optional (Settings › iCloud Sync). Saved logins, SSH keys and connections sync between your devices through iCloud Keychain, which is end-to-end encrypted. GreyLink has no server. Off by default; turning it off keeps everything on the device. Requires iCloud Keychain to be on for your Apple Account. |
| **Tabs** | Every open session gets a tab across the top, and all sessions keep running in the background. Tabs show connection status and logging; **+** opens a new session; long-press for *New Session to …*, *Close Other Tabs*; drag to reorder; ⌘⇧] / ⌘⇧[ switch tabs on a hardware keyboard. |
| **RDP** | **Built-in RDP client** (FreeRDP 3), so the remote desktop runs inside GreyLink. TLS/NLA sign-in with saved logins and domain, RD Gateway, admin (console) session, a resolution choice (Fit to screen or 720p–1440p), and a certificate prompt (Always Trust / Trust Once). **Pointer:** an on-screen mouse pointer, moved by a finger (like a laptop trackpad), Apple Pencil (jumps to the tip) or an iPad mouse/trackpad. Tap anywhere = click at the pointer, tap twice = double-click, tap then touch and hold = long press (slide to drag), two-finger tap = right-click, two-finger drag = scroll (or pan when zoomed), pinch = zoom. Mouse buttons work directly (left, right, middle). See *Session › Pointer Controls*. **Keyboard:** software keyboard with an Esc/Tab/Ctrl/Alt/Win/arrows/F-keys/Ctrl+Alt+Del bar, and hardware keyboards sent as real scancodes. Logging records connection events, typed text and named input such as `<Click 812,440>` and `<Ctrl-Alt-Del>`. Handing off to Microsoft Windows App is still available (Settings › Open RDP in Windows App). |
| **Saved connections** | Name, protocol, host, port, login, notes and favorites. You can **rename** from a swipe action, the context menu, the detail screen or the editor. Duplicate, delete and search are also available. |
| **Saved logins** | Username plus a password or a key from the SSH key library, shared across connections. Passwords go in the **iOS Keychain** (`WhenUnlockedThisDeviceOnly`), and only metadata goes in app storage. With iCloud sync on, each login is also kept as one synchronizable iCloud Keychain item (`WhenUnlocked`). |
| **SSH keys** | A key library (sidebar › **SSH Keys**). **Generate** Ed25519, ECDSA P-256, ECDSA P-384 or RSA 3072 (for older servers) keys; **paste** a private key from the clipboard or **import** a key file. **Copy or share the public key** from the key's page, the key list (swipe right or long-press), the connection screen, the profile editor or the connection's long-press menu. **Install on Server** signs in once with a password and adds the key to `~/.ssh/authorized_keys`, like `ssh-copy-id`. Private keys stay in the Keychain. *Copy Private Key* is behind a confirmation and expires from the clipboard after 60 seconds. |
| **Key per profile** | Every SSH/SCP profile has an **SSH Key** picker in the editor, and in its long-press menu. The profile's key takes priority over the login's method, and the username comes from the login, or you're asked for just the username. A key login can also point at a library key. Deleting a key clears it from every profile and login that used it. |
| **Session logging** | Settings › *Log all sessions* writes every session to `Documents/Logs/CONNECTION-YYYY-MM-DD-HHMM.log`. The log records output, typed input (`>>>` lines) and events (`***` lines). Options: plain text, time stamps, keystroke recording. Logs are visible in the Files app and can be viewed and shared from inside the app. **SCP logs contain only the transfers:** one record per transfer with its stats (items, size, files, time, average speed) and every file transferred. |
| **Security** | Trust-on-first-use host keys with SHA256 fingerprints and a loud warning if a key changes. A known-hosts manager. An optional Face ID / Touch ID / passcode lock when the app goes to the background. |
| **Layout** | `NavigationSplitView`. On iPad and the unfolded iPhone Duo (7.58″) you get a sidebar with connections and active sessions next to the session. On the folded outer display (5.36″) and other iPhones it becomes a single navigation stack. You can keep several sessions open and switch between them. |

### SCP log format

SCP logs list only the transfers (after the header):

```
[12:40:16] DOWNLOAD  3 items · 48.2 MB · 5 files · 15s · 3.2 MB/s avg
           From /var/www/site → Downloads
           report.pdf  12.0 MB
           images/logo.png  1.1 MB
           images/hero.jpg  35.1 MB
[12:41:02] UPLOAD  notes.txt · 4 KB · 1 file · 1s · 4 KB/s avg
           From this device → /var/www/site
           notes.txt  4 KB
```

Failed and cancelled transfers are recorded the same way, with `FAILED` / `CANCELLED` and the error.

### Log format

File name: `CONNECTION-YYYY-MM-DD-HHMM.log`. *CONNECTION* is the connection's name, with only file-system-unsafe characters such as `/ : ? *` replaced by `_`. The time is local, in 24-hour format. If two sessions to the same connection start in the same minute, the second one is appended below a separator instead of overwriting the first.

```
================================================================
 GreyLink session log — One App. Every connection.
 Connection : Prod-Web01
 Protocol   : SSH
 Host       : 10.0.4.21:22
 User       : deploy
 Started    : 2026-12-05T11:02:09-05:00
================================================================
[11:02:09] *** Connecting to 10.0.4.21:22 as deploy
[11:02:10] *** Host key verified (ssh-ed25519 SHA256:3f9…)
[11:02:10] *** Authenticated
[11:02:10] Welcome to Ubuntu 24.04 LTS
[11:02:13] >>> uptime
[11:02:13] deploy@web01:~$ uptime
[11:02:13]  11:02:13 up 41 days,  3:12,  1 user,  load average: 0.08, 0.05, 0.01
[11:02:20] >>> exit
[11:02:20] *** Remote session ended (exit status 0)
```

## Building

Requirements: **Xcode 16 or later** (the project uses synchronized folders) and an iOS 17+ SDK. Deployment target is iOS 17.

1. Open `GreyLink.xcodeproj`. Xcode resolves the Swift packages automatically:
   - `pennjenningsxi/greylink-freerdp` (FreeRDP + OpenSSL, the built-in RDP engine)
   - `apple/swift-nio` (NIOCore), `apple/swift-nio-ssh` (NIOSSH), `apple/swift-nio-transport-services`
   - `migueldeicaza/SwiftTerm` (pinned to 1.2.x)
2. Select the **GreyLink** target › *Signing & Capabilities* and choose your team. The bundle identifier is `com.greyxi.GreyLink`.
3. Run on an iPhone Duo, an iPhone, an iPad or a simulator.

If you prefer XcodeGen, `project.yml` regenerates the same project with `xcodegen`.

## Project layout

```
GreyLink/
  App/            App entry, settings keys, app lock
  Models/         Connection, Credential
  Storage/        JSON stores, Keychain, known hosts
  Networking/
    SSH/          NIO SSH transport, auth, shell/exec channels, key parsing & generation
    SCP/          SCP upload/download + remote directory listing
    RDP/          Windows App hand-off (rdp:// link, .rdp export)
  RDPEngine/      Built-in RDP client: GLRDPBridge.c (FreeRDP), RDPEngine.swift, RDPCanvasView.swift
  Sessions/       Session models (terminal, SCP, RDP) and SessionManager
  Logging/        SessionLogger + ANSI stripper
  Views/          SwiftUI screens
  Assets.xcassets App icon and logo mark (from the supplied logo), accent and launch colors
```

## Notes and limits

- **SSH keys:** Ed25519, ECDSA (P-256/384/521) and RSA (2048 bits or more) keys in OpenSSH or PEM format can be imported. Logins saved by an earlier build with an embedded key are moved into the key library automatically at launch. Passphrase-protected keys are not decrypted. To use one, remove the passphrase with `ssh-keygen -p`, or generate a key in GreyLink and add its public key to `~/.ssh/authorized_keys`.
- **RSA and older servers:** GreyLink includes SwiftNIO SSH with RSA support added (`Packages/swift-nio-ssh`, see its `GREYLINK-CHANGES.md`). RSA host keys and RSA logins use `rsa-sha2-512`/`rsa-sha2-256`. For servers older than OpenSSH 7.2 that only know `ssh-rsa` (SHA-1), GreyLink falls back to it and shows a warning. It also warns when a server's RSA key is shorter than 2048 bits. RSA keys under 2048 bits can't be used to sign in. Servers that offer only CBC/CTR ciphers or `diffie-hellman` key exchange (OpenSSH older than 6.5) still can't connect. The error message now lists what the server offered. Password and public-key authentication are supported. Keyboard-interactive (OTP prompts) is not.
- **SCP** needs the `scp` program on the server, which is standard with OpenSSH. Recent OpenSSH *clients* default to SFTP, but servers still provide `scp -t/-f`.
- **RDP engine:** FreeRDP 3.30 and OpenSSL 3.5 come prebuilt from the Swift package **[pennjenningsxi/greylink-freerdp](https://github.com/pennjenningsxi/greylink-freerdp)**. Xcode downloads it automatically with the other packages, so there's nothing to build or run on your Mac. GitHub Actions builds that package on a GitHub-hosted Mac. To update FreeRDP: on GitHub, **Actions › Build FreeRDP.xcframework › Run workflow**, then in Xcode **File › Packages › Update to Latest Package Versions**. (`Scripts/build-freerdp-ios.sh` is the same build, kept only for offline use.) If the package can't be fetched, the app still builds and RDP opens in Windows App.
- **RDP limits (this build):** the pointer is always an arrow (the server's cursor shapes, such as the text I-beam, aren't shown yet); no clipboard sharing, audio, drive or printer redirection, or RemoteApp yet. Graphics use RemoteFX/NSCodec through FreeRDP's software renderer (the newer GFX pipeline isn't enabled yet). Azure AD / Entra sign-in isn't supported. The RDP log can't capture the screen, only connection events and input.
- Session logs are written with `completeUntilFirstUserAuthentication` protection, so a running session can still log briefly after the screen locks. Typed input can include passwords entered at remote prompts such as `sudo`; you can turn off *Record typed input* in Settings.
