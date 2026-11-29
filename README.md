# CAKE Switch

**Turn SQM / CAKE on and off on your OpenWrt router and access points from the Windows tray, with one click.**

[![Latest release](https://img.shields.io/github/v/release/duqsapps/cake-switch)](../../releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)

![CAKE Switch window with a router and an access point](docs/screenshot.png)

![Clicking the tray dot switches CAKE off and on; hovering shows the speed limits](docs/tray.gif)

CAKE is great against bufferbloat, but its bandwidth limit also caps your speed. Sometimes you want it off for a moment: a speed test, a big download, or checking whether SQM is the cause of a problem. Doing that in LuCI means logging in, finding the SQM page, unticking a box and saving, on every device. CAKE Switch does it in one click from the tray, and the dot next to the clock always shows whether CAKE is really active.

It's a single PowerShell script. It uses the OpenSSH client built into Windows 10 and 11, so there's nothing extra to install on the PC and nothing to install on the router beyond the standard OpenWrt `sqm-scripts` / `luci-app-sqm` setup. It sets `enabled` on your SQM queue(s), commits the change and restarts SQM. CAKE is then removed from (or added back to) the interface, and the setting survives a router reboot.

## Features

- **One-click tray toggle**: a dot next to the clock shows whether CAKE is on (blue), off (grey) or has a problem (orange). Left-click it to switch.
- **Shows your CAKE limits**: hover the dot to see the download / upload limits from your SQM settings.
- **Router and access points**: manage several OpenWrt devices in one list and switch one, some or all of them. Devices are contacted in parallel, so an offline AP doesn't hold up the rest.
- **Checks the real state**: "ON" means a `cake` qdisc is actually active (read back with `tc`), not just that the setting is ticked. It re-checks every minute, so it also follows changes made in LuCI.
- **Takes care of flow offloading**: software and hardware flow offloading bypass CAKE, so turning CAKE on switches both off, and turning CAKE off puts them back the way they were.
- **Shows the settings that matter for CAKE**: flow offloading, packet steering and CAKE's RTT (e.g. "30 ms (regional)") for each device, right in the list.
- **Per-interface control**: switch every SQM queue on a device, or just one (e.g. `pppoe-wan`).
- **One-click SSH key setup**: enter each device's root password once, and switching works without a password after that.
- **Command line too**: `On`, `Off` and `Status` for scripts, desktop shortcuts, hotkeys and Task Scheduler.
- **Nothing to install on the router**: it only uses `uci` and the SQM init script that OpenWrt already has.
- **Small Windows installer** with Start menu entry, uninstaller and an optional *Start with Windows* (in the tray). Or run it straight from the folder without installing.

## Requirements

- Windows 10 or 11 (with the built-in OpenSSH client, which is on by default).
- OpenWrt with `sqm-scripts` / `luci-app-sqm` and an SQM queue using the `cake` queue discipline.
- SSH access to the router (and APs) as root.

## Install

Download **`CakeSwitch-Setup-<version>.exe`** from the [Releases](../../releases) page, run it and click through it (Windows asks for admin rights, because the app goes into `C:\Program Files\CAKE Switch`). You get a **CAKE Switch** entry in the Start menu, an optional desktop icon, an uninstaller under *Settings > Apps*, and *Start with Windows*, which starts the app in the tray when you sign in (ticked by default on a fresh install; an update keeps your current setting).

- The installed app keeps its device list per user, in `%APPDATA%\CAKE Switch\cake-switch.json`. To keep a list you already have, copy your old `cake-switch.json` there.
- The setup program isn't code-signed, so Windows SmartScreen may warn about an unknown publisher: click *More info > Run anyway*.
- Uninstalling removes the app, its shortcuts and your "Start with Windows" entry. The device list in `%APPDATA%` is kept.
- To build the setup program yourself: install NSIS 3 and run `build.cmd`, or `makensis installer\CakeSwitch.nsi`, which also works on Linux. The version comes from `$AppVersion` in `CakeSwitch.ps1`; `CakeSwitch.cmd -Action Version` prints it, and the window title shows it.

You can also run it without installing, straight from this folder, as described below.

## Files

| File | Purpose |
|---|---|
| `CakeSwitch-GUI.cmd` | Double-click to open the window: the device list with **On / Off / Refresh all / Add / Remove / Setup SSH key** buttons |
| `CakeSwitch.cmd` | Command-line launcher (handy for shortcuts and Task Scheduler) |
| `CakeSwitch.ps1` | The actual script |
| `cake-switch.json` | Your device list. It's created and updated automatically by the GUI. See `cake-switch.example.json` |

## Multiple devices (router + access points)

The window shows one row per OpenWrt device, with **Name, IP address, User, Port, Interface** and the live **Status**.

- **Change an IP address (or anything else) at any time**: double-click the cell (or select it and press F2), type, and press Enter. The change is saved right away, and the device's status is re-read.
- **Add device / Remove**: manage the list. Removing a device only removes it from the list; nothing changes on the device.
- **On / Off** act on the selected row(s). Ctrl-click or Shift-click to switch several devices at once. Devices are contacted in parallel, so an offline AP doesn't hold up the others.
- **Interface**: leave it empty to switch every SQM queue on that device together (the cell then shows them in grey, e.g. *all: lan1, usb0*), e.g. the WAN queue and a backup link's queue (see *Backup internet link* below). Set it (e.g. `pppoe-wan` on the router, `br-lan` or `eth0` on an AP) to switch only that queue.
- **MIXED** in the Status column means some of the device's queues are enabled and others aren't (e.g. after a change in LuCI). Click On or Off to switch them all the same way.
- Double-click a **Status** cell to see details (queues, interfaces, qdisc, errors).

Each access point needs `luci-app-sqm` installed and an SQM queue configured on it, just like the router.

## Tray icon

While the app runs, a dot in the notification area (next to the clock) shows the state of the **first device in the list** (the main one, usually your router):

| Dot | Meaning |
|---|---|
| Blue | CAKE is ON |
| Grey | CAKE is OFF |
| Orange | Error, MIXED (some queues on, some off), or SQM enabled but CAKE not active |
| Grey ring (hollow) | Checking or switching |
| Dot with a white **?** | The last state shown, not checked in the last 15 seconds. Point at the dot to check again. |

- **Left-click** the dot to switch CAKE on the main device: blue turns it OFF, grey turns it ON (it shows a hollow ring while switching). If the state is unknown or an error, the click opens the window instead. **Right-click** it for *Turn on / Turn off / Refresh* (for the main device), *Start with Windows*, *Open window* and *Exit*.
- Closing or minimising the window only hides it. The app keeps running in the tray until you choose **Exit**.
- Hover over the dot to see the state and, when CAKE is on, its speed limits (download / upload, as set in SQM). The window's Status column shows them too.
- The state is re-checked in the background (all devices while the window is open), so the dot follows changes made from another PC running CAKE Switch or in LuCI. Choose how often under **Check for changes** at the bottom of the window: 15 seconds to 1 hour, or *Only at start* (the default). Pointing at the dot, opening its menu or opening the window always checks right away. Each check is one SSH login, which the router writes to its system log, so a longer interval keeps that log tidier.
- To make a different device the main one, put it first in `cake-switch.json`.
- **Start with Windows:** tick *Start with Windows* in the window (or in the tray menu). CAKE Switch then starts minimized to the tray when you sign in. Untick it to stop. (It's stored as a "CAKE Switch" entry under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, and it also shows under *Settings > Apps > Startup*.)
- Only one copy runs at a time: opening CAKE Switch again just brings the running window to the front.
- `CakeSwitch-GUI.cmd -Tray` starts it minimized to the tray by hand.

## Setup (once)

1. **Configure SQM** on each device (Network → SQM QoS in LuCI) with queue discipline `cake`.
2. Open **`CakeSwitch-GUI.cmd`**. Fix the IP of the first row and use **Add device** for your APs.
3. **Install your SSH key** on each device so switching works without a password. Select the row, click **Setup SSH key**, and enter that device's root password once in the console window that opens. The key (`%USERPROFILE%\.ssh\id_ed25519`) is created the first time and reused for every device.
   (If `ssh` is missing, enable it under *Settings → Apps → Optional features → OpenSSH Client*.)

## Command line

```
CakeSwitch.cmd -Action List                       # show saved devices
CakeSwitch.cmd -Action Status                     # status of all devices
CakeSwitch.cmd -Action Off -Device "Main router"
CakeSwitch.cmd -Action On -Device "AP*"           # wildcards match name or IP
CakeSwitch.cmd -Action Off -Device *              # all devices
CakeSwitch.cmd -Action Off -Router 192.168.1.9    # any IP, without saving it
CakeSwitch.cmd -Action SetupKey -Device "AP 2"
```
If you have more than one device, `On` / `Off` need `-Device`, so you can't switch everything by accident. On failure the exit code is `1`.

You can open several windows at once. You can also keep separate device lists with `-ConfigFile other.json`.

### One-click desktop shortcuts

Right-click the desktop → *New → Shortcut* and point it to, for example:
```
"C:\path\to\cake-switch\CakeSwitch.cmd" -Action On -Device "AP 1"
```
You can also give a shortcut a keyboard hotkey in its Properties.

## What runs on the router

On each device, for each SQM queue (filtered by `Interface` if you set one):
```sh
uci set sqm.<queue>.enabled=0|1
uci commit sqm
/etc/init.d/sqm restart
```
The status is then read back with `uci` and `tc qdisc show`, so "ON" means a `cake` qdisc is really active.

Flow offloading (*Network → Firewall → Routing/NAT Offloading* in LuCI) lets traffic skip the queues, so CAKE can't shape it. Before turning CAKE on, the current `flow_offloading` and `flow_offloading_hw` settings of `firewall.@defaults[0]` are saved to `/etc/cake-switch.offload` on the device and both are set to 0 (then `uci commit firewall` and a firewall reload). Turning CAKE off turns back on only what it turned off, and only if it is still off, so a change you made in the meantime (e.g. in LuCI) is kept. Then it deletes the file. Because the file is on the device, it works the same from every PC. Devices without a firewall config (e.g. dumb APs) are left alone. To leave offloading alone, untick **Turn offloading off with CAKE** in the window (ticked by default; one setting for all devices). Turning CAKE off still undoes an earlier switch-off. `Status` shows the current and the saved offloading settings.

**Agent flowtable** (optional, router-side): if the device has an fw4 include `firewall.agent_offload` with `/etc/agent-offload.sh`, which loads a separate hardware-offload flowtable `ft_agent` (for LAN traffic that shouldn't go through CAKE) while global offloading is off, the window shows an **Agent flowtable** column next to **Global flow offloading**, read after the firewall reload: *active* (`ft_agent` loaded), *not needed* (global offloading is on), **NOT loaded** (that traffic runs through the CPU; check `logread | grep agent-offload`) or **conflict** (both flowtables loaded; the firewall reload failed). Hover the cell for the full text. The column only appears when a device has it.

## Backup internet link (phone)

On a router with a netifd interface named `phone` (e.g. a phone on USB tethering, with its own SQM queue on `usb0`), the window shows a badge at the top, and the tray tooltip shows the same line:

- **Internet: WAN (lan1)** (green): the router uses the normal WAN. Hover the badge to see whether the phone is on standby or not connected.
- **Internet: PHONE (usb0)** (amber): the internet goes through the phone, because a failover watchdog added a `default ... metric 5` route via the phone or the WAN link is down.
- **Internet: DOWN** (red): no route to 1.1.1.1, or it doesn't answer a ping.

It comes from `ip route get 1.1.1.1`, `ip route show default metric 5`, `ifstatus phone` and one ping, in the same SSH call as the status. The details also show the last lines of `logread -e phone-failover`. While *Check for changes* is off or slower than 30 seconds, a router like this is still re-checked every 30 seconds, so a failover shows up on its own.

If the router answers `http://<address>/cgi-bin/phonestat` with JSON, a **Phone status** button (also in the tray menu) opens `http://<address>/phone.html`. Next to it is a line with the phone's battery level, trend and temperature, in orange when the battery is 43 °C or hotter, or below 20 % and not charging.

With CAKE on and the phone unplugged, the phone's queue is enabled but can't be active. The details show it as *phone: not connected*, and the device still counts as ON. When the phone comes back, SQM's hotplug starts its queue.

## Troubleshooting

- **"SSH ... failed: Permission denied"**: select the device and click **Setup SSH key**.
- **"The device's SSH host key changed (replaced device?)"**: the device at that address was replaced, reset or reinstalled. Select it and click **Setup SSH key**: it shows the new key's fingerprint and, if you type `yes`, forgets the old key, accepts the new one and installs your key on the device (enter its password once). If you didn't replace or reset it, answer no: a changed key can also mean someone is impersonating the device.
- **"no SQM queues found"**: install and configure `luci-app-sqm` on that device first.
- **"Enabled, not active"**: SQM is enabled but no cake qdisc is installed. Either the queue uses another qdisc (e.g. `fq_codel`) or SQM failed to start. Check `logread | grep SQM` on the router.
- **Very old router firmware** whose dropbear doesn't support ed25519 keys: create an RSA key with `ssh-keygen -t rsa -b 4096 -f %USERPROFILE%\.ssh\id_rsa_router`. Then set `"KeyFile"` in `cake-switch.json` to that path and run the key setup again.

## License

MIT, see [LICENSE](LICENSE). Changes are listed in [CHANGELOG.md](CHANGELOG.md).
