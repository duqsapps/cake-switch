# Changelog

## 1.11.0 (2026-11-29)

For a router with a backup internet link: a phone on USB tethering (netifd interface `phone`) with its own SQM queue.

- **Internet badge** at the top of the window and in the tray tooltip: **Internet: WAN (lan1)** (green), **Internet: PHONE (usb0)** (amber) or **Internet: DOWN** (red), from the route the router uses to 1.1.1.1 and a ping. Hover it for details: *phone standby*, *phone not connected* or *watchdog failover active*. The details also show the last `phone-failover` log lines. A router with a backup link is re-checked every 30 s even when *Check for changes* is off or slower, so a failover shows up without clicking Refresh.
- **Phone status** button (and tray menu item) that opens `http://<router>/phone.html`, with a line next to it from `/cgi-bin/phonestat`: battery %, trend, temperature, in orange when the battery is hot (43 °C or more) or below 20 % and not charging. Only shown for a device that has that page.
- New **MIXED** state when some SQM queues are enabled and others aren't (e.g. after a change in LuCI). One click of On or Off brings them into line.
- The phone's queue while the phone is unplugged shows as *phone: not connected* in the details, not as a problem; CAKE still counts as ON.
- Unchanged: with an empty Interface, On and Off switch all SQM queues of the device together (here lan1 and the phone). The empty Interface cell now shows which ones, in grey, e.g. *all: lan1, usb0* (the saved value stays empty).

## 1.10.0 (2026-11-16, not released separately: included in 1.11.0)

- New **Agent flowtable** column next to **Global flow offloading**, for a router with an "agent flowtable" (`ft_agent`, set up via the fw4 include `firewall.agent_offload`): **active** (bold green), *not needed*, **NOT loaded** (orange) or **conflict** (red); hover it for the full text. It's read after the firewall reload, so it's up to date after every On/Off. The column only appears when a device has it.
- The flow offloading column is now called **Global flow offloading** and shows hardware offloading as **hw** (bold green) instead of "sw + hw". OpenWrt needs the software option on for hardware offloading to work, so both on means hardware offloading; the hardware option alone shows as "off (hw needs sw)". The column shows only the current setting, no longer "(... on without CAKE)"; the details still show what is restored when CAKE is turned off.

## 1.9.0 (2026-11-12)

- Replacing a router or AP at the same address no longer breaks things for good: its status says the SSH host key changed, and **Setup SSH key** shows the new key's fingerprint and, after you confirm, swaps the old key for the new one and installs your key on the new device in one go.

## 1.8.0 (2026-11-11)

- Turning CAKE on now saves the firewall's software and hardware flow offloading settings on the device and switches both off, because offloaded traffic bypasses CAKE. Turning CAKE off turns back on only what it turned off, and only if it's still off, so changes you make in LuCI meanwhile are kept. The firewall is only reloaded when a setting actually changes. The saved state is kept on the device (`/etc/cake-switch.offload`), so it works from any PC.
- New **Turn offloading off with CAKE** checkbox in the window (ticked by default) to switch this on or off.
- New columns in the device list: **Flow offloading** (off, sw = software, hw = hardware, and what is on without CAKE), **Packet steering** (off / on / on, all CPUs) and **CAKE RTT** (e.g. "30 ms (regional)"; from the running CAKE, else from the SQM options, default 100 ms). The details and the command line show them too.

## 1.6.1 (2026-11-01)

- The tray dot no longer has a white border.

## 1.6.0 (2026-11-01)

- The tray dot shows a white "?" when the main device's state hasn't been checked in the last 15 seconds, so you can tell a fresh state from an old one. Pointing at the dot checks again and the "?" goes away.
- **Check for changes** now defaults to *Only at start*. If you already picked an interval, it's kept.

## 1.5.0 (2026-11-01)

- New **Check for changes** setting in the window: every 15 seconds, 30 seconds, 1 minute, 5 minutes, 10 minutes, 15 minutes, 1 hour, or only at start (default 10 minutes). Pointing at the tray icon, opening its menu or the window still checks right away.

## 1.4.0 (2026-11-01)

- Follows changes made from other PCs (or LuCI) much sooner: the state is re-checked every 15 seconds instead of every minute, right away when you point at the tray icon or open its menu or the window, and for all devices while the window is open.
- Running a second copy of CakeSwitch (e.g. from a download folder) no longer points "Start with Windows" at that copy; the entry is only updated if the copy it points to was moved or deleted.

## 1.3.0 (2026-11-01)

- Shows the CAKE speed limits (from the SQM settings) when CAKE is on: in the tray tooltip, the Status column and the command line, e.g. "down 200 / up 50 Mbit".
- Clearer error when a device can't be reached: shows ssh's own message instead of "pipe has been ended".

## 1.2.1 (2026-11-01)

- Updating keeps your "Start with Windows" setting: the installer's option is only ticked by default on a fresh install.

## 1.2.0 (2026-11-01)

- New colours: blue = ON, grey = OFF; a hollow grey ring while checking or switching.
- The installer has a "Start with Windows (in the tray)" option, ticked by default. Before, autostart was only off until you ticked it in the app.

## 1.1.0 (2026-11-01)

- Left-click the tray icon to switch CAKE on the main device (green: turn off, red: turn on). Open the window from the right-click menu.

## 1.0.0 (2026-10-31)

First release.

- Switch SQM / CAKE on and off on OpenWrt routers and access points over SSH, from a window or the command line.
- Device list with editable name, IP address, user, port and SQM interface; several devices are switched in parallel.
- Tray icon showing the main device's state (green ON, red OFF), with Turn on / Turn off in its menu.
- "Start with Windows" option that starts the app minimized to the tray.
- One-click SSH key setup per device.
- Windows installer (Program Files, Start menu entry, uninstaller).
