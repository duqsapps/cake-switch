<#
.SYNOPSIS
    Switch SQM/CAKE on or off on one or more OpenWrt devices (router, access points) from Windows.

.DESCRIPTION
    Connects to each device with the OpenSSH client built into Windows 10/11 and flips the
    "enabled" flag of its SQM queue(s) (sqm-scripts / luci-app-sqm), then restarts SQM so CAKE
    is actually removed from / added to the interface.

    Devices are stored in cake-switch.json next to this script, or, when installed with the setup
    program, in %APPDATA%\CAKE Switch\cake-switch.json. Run without -Action to open the
    GUI, where devices can be added, removed and edited (name, IP address, user, port, interface)
    at any time.

.EXAMPLE
    .\CakeSwitch.ps1                                   # GUI
.EXAMPLE
    .\CakeSwitch.ps1 -Tray                             # GUI, starting hidden in the notification area
.EXAMPLE
    .\CakeSwitch.ps1 -Action Status                    # status of all devices
.EXAMPLE
    .\CakeSwitch.ps1 -Action Off -Device "Main router"
.EXAMPLE
    .\CakeSwitch.ps1 -Action On -Device AP*            # wildcards match name or address
.EXAMPLE
    .\CakeSwitch.ps1 -Action Off -Router 192.168.1.3 -Interface br-lan      # ad-hoc device, not saved
.EXAMPLE
    .\CakeSwitch.ps1 -Action SetupKey -Device "AP 1"   # one-time: install your SSH key on a device
#>
[CmdletBinding()]
param(
    [ValidateSet('Gui', 'Status', 'On', 'Off', 'List', 'SetupKey', 'Version')]
    [string]$Action = 'Gui',
    # Saved device(s) to act on, by name or address; wildcards allowed. Default for Status/List: all.
    [string[]]$Device,
    # Ad-hoc device instead of a saved one.
    [string]$Router,
    [string]$User = 'root',
    [int]$Port = 22,
    # Only touch SQM queues bound to this interface (e.g. eth1, pppoe-wan, br-lan). Empty = all queues.
    [string]$Interface = '',
    [string]$KeyFile,
    # Default: cake-switch.json next to this script (installed: %APPDATA%\CAKE Switch\cake-switch.json).
    [string]$ConfigFile,
    # GUI only: start hidden, with just the tray icon (e.g. for a Startup-folder shortcut).
    [switch]$Tray
)

$ErrorActionPreference = 'Stop'
# The one place the version is set; the installer (installer/CakeSwitch.nsi) reads it from here.
$AppVersion = '1.11.0'
$ScriptPath = $PSCommandPath
# Not a param() default: with [CmdletBinding()], Windows PowerShell 5.1 leaves $PSScriptRoot empty there.
# The setup program installs a CakeSwitch.installed marker: Program Files isn't writable, so the
# device list then lives in the user's profile.
$DefaultConfigFile = if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'CakeSwitch.installed')) {
    Join-Path $env:APPDATA 'CAKE Switch\cake-switch.json'
} else {
    Join-Path $PSScriptRoot 'cake-switch.json'
}
if (-not $ConfigFile) { $ConfigFile = $DefaultConfigFile }
$ConfigFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigFile)

# --- configuration -----------------------------------------------------------------------------
# cake-switch.json:
#   { "KeyFile": "", "Devices": [ { "Name": "Main router", "Address": "192.168.1.1",
#                                   "User": "root", "Port": 22, "Interface": "" }, ... ] }

function New-Device([string]$Name, [string]$Address, [string]$User = 'root', $Port = 22, [string]$Interface = '') {
    [pscustomobject]@{ Name = $Name; Address = $Address; User = $User; Port = $Port; Interface = $Interface }
}

function Get-FieldProblem([string]$Field, [string]$Value) {
    switch ($Field) {
        'Address' { if ($Value -and $Value -notmatch '^[A-Za-z0-9.:\[\]-]+$') { return "Invalid address: $Value" } }
        'User' { if ($Value -notmatch '^[A-Za-z0-9._-]+$') { return "Invalid user name: $Value" } }
        'Port' {
            $p = 0
            if (-not [int]::TryParse($Value, [ref]$p) -or $p -lt 1 -or $p -gt 65535) { return "Invalid port: $Value" }
        }
        'Interface' { if ($Value -notmatch '^[A-Za-z0-9._@-]*$') { return "Invalid interface name: $Value" } }
    }
    return $null
}

function Get-DeviceProblem($d) {
    if (-not $d.Address) { return "No IP address set for $($d.Name)." }
    foreach ($f in @('Address', 'User', 'Port', 'Interface')) {
        $problem = Get-FieldProblem $f "$($d.$f)"
        if ($problem) { return $problem }
    }
    return $null
}

function Read-Config {
    # CheckInterval: seconds between background status checks in the GUI; 0 = only when it starts.
    # ManageOffload: turn flow offloading off while CAKE is on (and back afterwards).
    $cfg = [pscustomobject]@{ KeyFile = ''; CheckInterval = 0; ManageOffload = $true; Devices = @() }
    if (Test-Path -LiteralPath $ConfigFile) {
        $json = Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json
        if ($json.KeyFile) { $cfg.KeyFile = $json.KeyFile }
        $ci = 0
        if ($null -ne $json.CheckInterval -and [int]::TryParse("$($json.CheckInterval)", [ref]$ci) -and $ci -ge 0) { $cfg.CheckInterval = $ci }
        if ($null -ne $json.ManageOffload) { $cfg.ManageOffload = [bool]$json.ManageOffload }
        if ($json.Devices) {
            $cfg.Devices = @($json.Devices | ForEach-Object {
                $u = if ($_.User) { $_.User } else { 'root' }
                $p = if ($_.Port) { $_.Port } else { 22 }
                New-Device $_.Name $_.Address $u $p "$($_.Interface)"
            })
        } elseif ($json.Router) {
            # Old single-router format.
            $u = if ($json.User) { $json.User } else { 'root' }
            $p = if ($json.Port) { $json.Port } else { 22 }
            $cfg.Devices = @(New-Device 'Router' $json.Router $u $p "$($json.Interface)")
        }
    }
    if ($cfg.Devices.Count -eq 0) { $cfg.Devices = @(New-Device 'Router' '192.168.1.1') }
    return $cfg
}

function Save-Config($cfg) {
    $ci = 0; [void][int]::TryParse("$($cfg.CheckInterval)", [ref]$ci)
    $data = [ordered]@{
        KeyFile = "$($cfg.KeyFile)"
        CheckInterval = $ci
        ManageOffload = [bool]$cfg.ManageOffload
        Devices = @($cfg.Devices | ForEach-Object {
            $p = 22; [void][int]::TryParse("$($_.Port)", [ref]$p)
            [ordered]@{ Name = "$($_.Name)"; Address = "$($_.Address)"; User = "$($_.User)"; Port = $p; Interface = "$($_.Interface)" }
        })
    }
    $dir = Split-Path -Parent $ConfigFile
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $data | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ConfigFile -Encoding UTF8
}

$Config = Read-Config
if ($PSBoundParameters.ContainsKey('KeyFile')) { $Config.KeyFile = $KeyFile }

function Get-SshExe {
    $cmd = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($p in @("$env:WINDIR\System32\OpenSSH\ssh.exe", "$env:WINDIR\Sysnative\OpenSSH\ssh.exe")) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    throw "ssh.exe not found. Install it via Settings > Apps > Optional features > 'OpenSSH Client'."
}

function Get-SshArgs($d) {
    $a = @('-p', "$($d.Port)", '-o', 'ConnectTimeout=6', '-o', 'StrictHostKeyChecking=accept-new')
    if ($Config.KeyFile) { $a += @('-i', $Config.KeyFile) }
    return $a
}

# --- the shell script that runs on the device --------------------------------------------------
# Prints machine-readable lines:
#   QUEUE <section> <interface> <enabled 0|1> <qdisc> <active 0|1> <download kbit/s> <upload kbit/s> <rtt>
#         (active = a cake qdisc is installed on the interface or its ifb4<interface>; empty fields are '-';
#          rtt = CAKE's rtt per direction, comma-separated: from tc while CAKE runs (e.g. 30ms), else from
#          the SQM options ("rtt 50ms" or a keyword like regional), '-' = not set (CAKE's default, 100 ms))
#   STEER <packet_steering 0|1|2|-> <number of CPUs>
#   OFFLOAD <software 0|1|-> <hardware 0|1|-> <saved software> <saved hardware>
#         (firewall flow offloading now, and what it was before CAKE was turned on; '-' = not set)
#   AGENTFT <installed 0|1> <loaded 0|1> <globalft 0|1>
#         (only on a device with the "agent flowtable" set up: fw4 include firewall.agent_offload and
#          /etc/agent-offload.sh, which loads the hardware-offload flowtable ft_agent for LAN <-> agent
#          subnet traffic while global offloading is off; loaded = ft_agent exists, globalft = fw4's own
#          flowtable ft exists. Printed last, after any firewall reload above has finished.)
#   UPLINK <dev> <failover 0|1> <phone up true|false> <ping ok 0|1> <phone device>
#         (only on a router with a backup WAN interface "phone", e.g. a phone on USB tethering:
#          dev = the device the route to 1.1.1.1 uses (lan1 = WAN, usb0 = phone, '-' = no route);
#          failover = the failover watchdog's "default ... metric 5" route exists; ping = 1.1.1.1 answers)
#   PFLOG <line>   the last lines of "logread -e phone-failover" (same routers)
#   ERROR <message>
# Flow offloading bypasses the qdiscs, so CAKE can't shape that traffic. Turning CAKE on saves the
# offloading settings in /etc/cake-switch.offload on the device and turns both off; turning CAKE off
# puts them back. The file lives on the device, so every PC sees the same saved state.

$RemoteScript = @'
OFFL=/etc/cake-switch.offload
FW='firewall.@defaults[0]'
fw_apply() {
    if ! uci commit firewall; then echo "ERROR uci commit firewall failed"; exit 3; fi
    # Only reload a firewall that is in use (an AP may have the config but the service disabled).
    /etc/init.d/firewall enabled 2>/dev/null && /etc/init.d/firewall reload >/dev/null 2>&1
}
hasfw=0; uci -q get "$FW" >/dev/null 2>&1 && hasfw=1

secs=""
for s in $(uci -X show sqm 2>/dev/null | sed -n 's/^sqm\.\([^.=]*\)=queue$/\1/p'); do
    if [ -z "$IFACE" ] || [ "$(uci -q get sqm.$s.interface)" = "$IFACE" ]; then
        secs="$secs $s"
    fi
done
if [ -z "$secs" ]; then
    if [ -n "$IFACE" ]; then echo "ERROR no SQM queue for interface $IFACE"
    else echo "ERROR no SQM queues found (is sqm-scripts installed and configured?)"; fi
    exit 2
fi

# On (if OFFLOAD=1, the "Turn offloading off with CAKE" setting): remember the offloading settings
# (only the first time, so a second "on" can't overwrite them with "off"), then turn both off before
# starting SQM.
if [ "$ACTION" = "on" ] && [ "$OFFLOAD" = 1 ] && [ $hasfw = 1 ]; then
    if [ ! -f "$OFFL" ]; then
        echo "$(uci -q get "$FW.flow_offloading" || echo -) $(uci -q get "$FW.flow_offloading_hw" || echo -)" > "$OFFL"
    fi
    ch=0
    for o in flow_offloading flow_offloading_hw; do
        if [ "$(uci -q get "$FW.$o")" = 1 ]; then uci set "$FW.$o=0"; ch=1; fi
    done
    [ $ch = 1 ] && fw_apply
fi

if [ "$ACTION" = "on" ] || [ "$ACTION" = "off" ]; then
    v=0; [ "$ACTION" = "on" ] && v=1
    for s in $secs; do uci set sqm.$s.enabled=$v; done
    if ! uci commit sqm; then echo "ERROR uci commit sqm failed"; exit 3; fi
    /etc/init.d/sqm restart >/dev/null 2>&1
fi

# Off: always (whatever OFFLOAD says, so unticking the setting while CAKE is on can't leave
# offloading off), undo only our own change: turn a setting back on if it was on before CAKE and is still off
# (0, as we left it). A change made meanwhile, e.g. in LuCI, is kept.
if [ "$ACTION" = "off" ] && [ -f "$OFFL" ]; then
    if [ $hasfw = 1 ]; then
        read sw hw < "$OFFL"
        ch=0
        for pair in "flow_offloading $sw" "flow_offloading_hw $hw"; do
            set -- $pair
            if [ "$2" = 1 ] && [ "$(uci -q get "$FW.$1")" = 0 ]; then uci set "$FW.$1=1"; ch=1; fi
        done
        [ $ch = 1 ] && fw_apply
    fi
    rm -f "$OFFL"
fi

for s in $secs; do
    i=$(uci -q get sqm.$s.interface)
    a=0
    if [ -n "$i" ]; then
        ifb=$(echo "ifb4$i" | cut -c 1-15)
        for dev in "$i" "$ifb"; do
            tc qdisc show dev "$dev" 2>/dev/null | grep -q '^qdisc cake ' && a=1
        done
    fi
    r=""
    if [ $a = 1 ]; then
        for dev in "$i" "$ifb"; do
            x=$(tc qdisc show dev "$dev" 2>/dev/null | sed -n 's/^qdisc cake .* rtt \([^ ]*\).*/\1/p' | head -n 1)
            [ -n "$x" ] && r="$r,$x"
        done
    else
        for opt in eqdisc_opts iqdisc_opts; do
            o=" $(uci -q get sqm.$s.$opt) "
            x=$(echo "$o" | sed -n 's/.* rtt \([^ ]*\) .*/\1/p')
            if [ -z "$x" ]; then
                for k in datacentre lan metro regional internet oceanic satellite interplanetary; do
                    case "$o" in *" $k "*) x=$k;; esac
                done
            fi
            r="$r,${x:--}"
        done
    fi
    r=${r#,}
    echo "QUEUE $s ${i:--} $(uci -q get sqm.$s.enabled || echo 0) $(uci -q get sqm.$s.qdisc || echo -) $a $(uci -q get sqm.$s.download || echo 0) $(uci -q get sqm.$s.upload || echo 0) ${r:--}"
done
echo "STEER $(uci -q get network.globals.packet_steering || echo -) $(grep -c ^processor /proc/cpuinfo 2>/dev/null || echo 0)"
if [ $hasfw = 1 ]; then
    saved="- -"; [ -f "$OFFL" ] && saved=$(cat "$OFFL")
    echo "OFFLOAD $(uci -q get "$FW.flow_offloading" || echo -) $(uci -q get "$FW.flow_offloading_hw" || echo -) $saved"
fi
if uci -q get firewall.agent_offload >/dev/null 2>&1 && [ -f /etc/agent-offload.sh ]; then
    al=0; nft list flowtable inet fw4 ft_agent >/dev/null 2>&1 && al=1
    ag=0; nft list flowtable inet fw4 ft >/dev/null 2>&1 && ag=1
    echo "AGENTFT 1 $al $ag"
fi
if uci -q get network.phone >/dev/null 2>&1; then
    dev=$(ip route get 1.1.1.1 2>/dev/null | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n 1)
    f5=0; ip route show default metric 5 2>/dev/null | grep -q . && f5=1
    pu=$(ifstatus phone 2>/dev/null | jsonfilter -e '@.up' 2>/dev/null); [ -n "$pu" ] || pu=false
    net=1; ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 || net=0
    pd=$(uci -q get network.phone.device)
    [ -n "$pd" ] || pd=$(ifstatus phone 2>/dev/null | jsonfilter -e '@.l3_device' 2>/dev/null)
    echo "UPLINK ${dev:--} $f5 $pu $net ${pd:--}"
    logread -e phone-failover 2>/dev/null | tail -n 3 | sed 's/^/PFLOG /'
fi
'@

# --- running it: jobs are started without waiting, so several devices are handled in parallel ---

function Start-CakeJob($d, [ValidateSet('on', 'off', 'status')][string]$Verb) {
    $job = [pscustomobject]@{ Device = $d; Process = $null; Out = $null; Err = $null; Started = Get-Date; Error = $null }
    $problem = Get-DeviceProblem $d
    if ($problem) { $job.Error = $problem; return $job }
    try {
        # The script is fed via stdin to "sh -s", which avoids all Windows command-line quoting issues.
        # BatchMode makes ssh fail instead of hanging on a password prompt nobody can see.
        $argList = @('-o', 'BatchMode=yes') + (Get-SshArgs $d) + @("$($d.User)@$($d.Address)", 'sh', '-s')
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = Get-SshExe
        $psi.Arguments = ($argList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $job.Process = [System.Diagnostics.Process]::Start($psi)
        $job.Out = $job.Process.StandardOutput.ReadToEndAsync()
        $job.Err = $job.Process.StandardError.ReadToEndAsync()
        # The leading newline keeps a UTF-8 BOM, which .NET Framework writes to stdin when the console
        # code page is 65001, on a line of its own instead of corrupting "ACTION=...".
        $offl = if ($Config.ManageOffload) { 1 } else { 0 }
        $script = "`nACTION=$Verb`nIFACE=$($d.Interface)`nOFFLOAD=$offl`n" + $RemoteScript
        # If ssh fails at once (host down, key refused) it exits before reading its input, and the write
        # fails with "broken pipe" / "pipe has been ended". Ignore that: the exit code and ssh's own
        # error message, reported by Complete-CakeJob, say what really went wrong.
        try {
            $job.Process.StandardInput.Write($script.Replace("`r`n", "`n"))
            $job.Process.StandardInput.Close()
        } catch { }
    } catch {
        $job.Error = $_.Exception.Message
    }
    return $job
}

function Test-CakeJobDone($job) {
    return (-not $job.Process) -or $job.Process.HasExited -or ((Get-Date) - $job.Started).TotalSeconds -gt 45
}

function Complete-CakeJob($job) {
    $d = $job.Device
    $result = [pscustomobject]@{ Device = $d; Active = $false; Enabled = $false; Queues = @(); Offload = $null; Steering = $null; AgentFt = $null; Uplink = $null; PhoneLog = @(); Error = $job.Error }
    if (-not $job.Process) { return $result }
    $p = $job.Process
    if (-not $p.HasExited) {
        try { $p.Kill() } catch { }
        $result.Error = "Timed out talking to $($d.Address)."
        return $result
    }
    $p.WaitForExit()
    $out = $job.Out.Result
    $err = $job.Err.Result.Trim()

    foreach ($line in ($out -split "`n")) {
        if ($line -match '^PFLOG (.*)$') { $result.PhoneLog += $Matches[1].Trim(); continue }
        $f = $line.Trim() -split '\s+'
        switch ($f[0]) {
            'QUEUE' {
                $down = 0; $up = 0
                if ($f.Count -gt 6) { [void][int]::TryParse($f[6], [ref]$down) }
                if ($f.Count -gt 7) { [void][int]::TryParse($f[7], [ref]$up) }
                $rtt = if ($f.Count -gt 8) { $f[8] } else { '' }
                $q = [pscustomobject]@{ Section = $f[1]; Interface = $f[2]; Enabled = ($f[3] -eq '1'); Qdisc = $f[4]; Active = ($f[5] -eq '1')
                                        Download = $down; Upload = $up; Rtt = $rtt }
                $result.Queues += $q
                if ($q.Enabled) { $result.Enabled = $true }
                if ($q.Active) { $result.Active = $true }
            }
            'OFFLOAD' {
                if ($f.Count -ge 5) {
                    $result.Offload = [pscustomobject]@{ Software = ($f[1] -eq '1'); Hardware = ($f[2] -eq '1')
                                                         Saved = ($f[3] -ne '-'); SavedSoftware = ($f[3] -eq '1'); SavedHardware = ($f[4] -eq '1') }
                }
            }
            'AGENTFT' {
                if ($f.Count -ge 4 -and $f[1] -eq '1') { $result.AgentFt = [pscustomobject]@{ Loaded = ($f[2] -eq '1'); GlobalFt = ($f[3] -eq '1') } }
            }
            'UPLINK' {
                if ($f.Count -ge 5) {
                    $pd = if ($f.Count -ge 6 -and $f[5] -ne '-') { $f[5] } else { '' }
                    $result.Uplink = [pscustomobject]@{ Dev = $f[1]; Failover = ($f[2] -eq '1'); PhoneUp = ($f[3] -eq 'true'); Net = ($f[4] -eq '1'); PhoneDev = $pd }
                }
            }
            'STEER' {
                $cpus = 0; if ($f.Count -gt 2) { [void][int]::TryParse($f[2], [ref]$cpus) }
                $result.Steering = [pscustomobject]@{ Value = "$($f[1])"; Cpus = $cpus }
            }
            'ERROR' { $result.Error = ($f[1..($f.Count - 1)] -join ' ') }
        }
    }
    if ($p.ExitCode -ne 0 -and -not $result.Error) {
        if ($p.ExitCode -eq 255) {
            $hint = ''
            if ($err -match 'Host key verification failed|REMOTE HOST IDENTIFICATION HAS CHANGED') {
                $result.Error = "The device's SSH host key changed (replaced device?). If you replaced it, select it and click 'Setup SSH key'."
                return $result
            } elseif ($err -match 'Permission denied') {
                $hint = "  (SSH key not installed on this device? use 'Setup SSH key')"
            }
            $result.Error = "SSH to $($d.User)@$($d.Address) failed: $err$hint"
        } else {
            $result.Error = "Command failed (exit $($p.ExitCode)). $err"
        }
    }
    return $result
}

# Mixed = some of the switched queues are enabled and some aren't (e.g. after a change in LuCI):
# one click of On or Off brings them into line. A queue that is enabled but not active because its
# interface is missing (the phone unplugged) still counts as ON.
function Get-StateText($r) {
    if ($r.Error) { return 'Error' }
    $en = @($r.Queues | Where-Object { $_.Enabled }).Count
    if ($en -gt 0 -and $en -lt @($r.Queues).Count) { return 'Mixed' }
    if ($r.Active) { return 'ON' }
    if ($r.Enabled) { return 'Enabled, not active' }
    return 'OFF'
}

# SQM's download/upload limits are in kbit/s; 0 means that direction isn't shaped.
function Format-Rate([int]$Kbit, [switch]$NoUnit) {
    if ($Kbit -le 0) { return 'unlimited' }
    if ($Kbit -ge 1000) { $n = ($Kbit / 1000).ToString('0.#', [System.Globalization.CultureInfo]::InvariantCulture); $u = 'Mbit' }
    else { $n = "$Kbit"; $u = 'kbit' }
    if ($NoUnit) { return $n } else { return "$n $u" }
}

# "down 200 / up 50 Mbit" for the queues where CAKE is active (several queues: one per interface).
function Get-LimitText($r) {
    $active = @($r.Queues | Where-Object { $_.Active })
    $parts = foreach ($q in $active) {
        $sameUnit = ($q.Download -ge 1000) -eq ($q.Upload -ge 1000) -and $q.Download -gt 0 -and $q.Upload -gt 0
        $t = if ($sameUnit) {
            "down $(Format-Rate $q.Download -NoUnit) / up $(Format-Rate $q.Upload)"
        } else {
            "down $(Format-Rate $q.Download) / up $(Format-Rate $q.Upload)"
        }
        if ($active.Count -gt 1) { "$($q.Interface): $t" } else { $t }
    }
    return (@($parts) -join '; ')
}

# CAKE's rtt presets (tc shows them as numbers, e.g. regional = 30ms).
$RttPresets = [ordered]@{ datacentre = 0.1; lan = 1; metro = 10; regional = 30; internet = 100; oceanic = 300; satellite = 1000; interplanetary = 3600000 }

# One rtt value ("30ms", "100us", "1s", "regional" or '-') as "30 ms (regional)".
function Format-OneRtt([string]$v) {
    if (-not $v -or $v -eq '-') { return '100 ms (internet, default)' }
    if ($RttPresets.Contains($v)) { $ms = $RttPresets[$v] }
    else {
        $m = [regex]::Match($v, '^([0-9.]+)(us|ms|s)?$')
        if (-not $m.Success) { return $v }
        $ms = [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
        switch ($m.Groups[2].Value) { 'us' { $ms = $ms / 1000 } 's' { $ms = $ms * 1000 } '' { $ms = $ms / 1000 } }
    }
    $num = if ($ms -ge 1000) { '{0:0.###} s' -f ($ms / 1000) } elseif ($ms -lt 1) { '{0:0.###} ms' -f $ms } else { '{0:0.###} ms' -f $ms }
    $num = $num -replace ',', '.'
    foreach ($k in $RttPresets.Keys) { if ([math]::Abs($RttPresets[$k] - $ms) -lt 0.0001) { return "$num ($k)" } }
    return $num
}

# The RTT of all queues, e.g. "30 ms (regional)"; different values are listed once each.
function Get-RttText($r) {
    $vals = @($r.Queues | ForEach-Object { "$($_.Rtt)" -split ',' } | ForEach-Object { Format-OneRtt $_ } | Select-Object -Unique)
    return ($vals -join ' / ')
}

# Firewall flow offloading as it is now: "hw", "sw" or "off" (sw/hw = software/hardware). What was on
# before CAKE is only in the details.
# fw4 needs flow_offloading=1 for flow_offloading_hw=1 to do anything, so both set = hardware offloading
# ("hw"), and hardware alone does nothing.
function Get-OffloadText($r) {
    $o = $r.Offload
    if (-not $o) { return 'n/a' }
    if ($o.Software -and $o.Hardware) { return 'hw' }
    if ($o.Software) { return 'sw' }
    if ($o.Hardware) { return 'off (hw needs sw)' }
    return 'off'
}

# Packet steering (network.globals.packet_steering: 0/unset = off, 1 = on, 2 = on, all CPUs).
function Get-SteeringText($r) {
    $st = $r.Steering
    if (-not $st) { return 'n/a' }
    $cpus = if ($st.Cpus -gt 0) { " ($($st.Cpus))" } else { '' }
    switch ($st.Value) {
        '2' { return "on, all CPUs$cpus" }
        '1' { return 'on (not all CPUs)' }
        default { return 'off' }
    }
}

# The router's "agent flowtable" (ft_agent: LAN <-> agent subnet hardware-offloaded while CAKE is on).
# $null when the device doesn't have it, else Short (for the window's column), Text and Level (Ok, Info, Warn, Error).
function Get-AgentFtStatus($r) {
    $a = $r.AgentFt
    if (-not $a) { return $null }
    $s = { param($level, $short, $text) [pscustomobject]@{ Level = $level; Short = $short; Text = $text } }
    if ($a.Loaded -and $a.GlobalFt) { return & $s 'Error' 'conflict' 'Agent flowtable conflict (ft_agent and global ft both loaded - firewall reload failed?)' }
    if ($a.Loaded) { return & $s 'Ok' 'active' 'Agent flowtable: active (LAN <-> agent hardware-offloaded)' }
    if ($a.GlobalFt) { return & $s 'Info' 'not needed' 'Agent flowtable: not needed (global offload covers it)' }
    return & $s 'Warn' 'NOT loaded' 'Agent flowtable: NOT loaded (LAN <-> agent runs through the CPU - check: logread | grep agent-offload)'
}

# The router's internet source, from UPLINK: $null on devices without a backup WAN, else Kind (WAN,
# PHONE, DOWN), Text (the badge), Detail and Level (Ok, Warn, Error).
function Get-UplinkStatus($r) {
    $u = $r.Uplink
    if (-not $u) { return $null }
    $s = { param($kind, $level, $text, $detail) [pscustomobject]@{ Kind = $kind; Level = $level; Text = $text; Detail = $detail } }
    $phone = if ($u.PhoneUp) { 'phone standby' } else { 'phone not connected' }
    if ($u.Dev -eq '-' -or -not $u.Net) {
        $why = if ($u.Dev -eq '-') { 'no route to the internet' } else { "no reply from 1.1.1.1 via $($u.Dev)" }
        return & $s 'DOWN' 'Error' 'Internet: DOWN' "$why, $phone"
    }
    if ($u.PhoneDev -and $u.Dev -eq $u.PhoneDev) {
        $why = if ($u.Failover) { 'watchdog failover active (WAN not answering)' } else { 'WAN link down, using the phone route' }
        return & $s 'PHONE' 'Warn' "Internet: PHONE ($($u.Dev))" $why
    }
    return & $s 'WAN' 'Ok' "Internet: WAN ($($u.Dev))" $phone
}

# One line from the router's /cgi-bin/phonestat JSON, e.g. "Phone 85% > 34.1 C" (with arrows and a degree
# sign); Warn when the battery is hot (>= 43 C) or low (< 20%) and not charging.
function Get-PhoneSummary($p) {
    if (-not $p) { return $null }
    if (-not $p.ok) {
        $st = if ($p.state) { " ($($p.state))" } else { '' }
        return [pscustomobject]@{ Text = "Phone not reachable$st"; Warn = $false }
    }
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $rate = $null; if ($null -ne $p.rate_pph) { $rate = [double]$p.rate_pph }
    $arrow = if ($null -ne $rate -and $rate -ge 0.5) { [char]0x25B2 } elseif ($null -ne $rate -and $rate -le -0.5) { [char]0x25BC } else { [char]0x25B6 }
    $text = "Phone $($p.level)% $arrow"
    if ($null -ne $rate -and [math]::Abs($rate) -ge 0.5) { $text += ' ' + $rate.ToString('+0.#;-0.#', $inv) + ' %/h' }
    if ($null -ne $p.temp_c) { $text += ' ' + ([double]$p.temp_c).ToString('0.#', $inv) + " $([char]0xB0)C" }
    $charging = ($p.status -eq 2) -or ($p.status -eq 5) -or ($null -ne $p.current_ma -and [double]$p.current_ma -gt 0)
    $warn = $false
    if ($null -ne $p.temp_c -and [double]$p.temp_c -ge 43) { $warn = $true; $text += ' - hot' }
    if ($null -ne $p.level -and [int]$p.level -lt 20 -and -not $charging) { $warn = $true; $text += ' - battery low' }
    return [pscustomobject]@{ Text = $text; Warn = $warn }
}

# http://<address>/<path> (IPv6 addresses in brackets).
function Get-DeviceUrl($d, [string]$Path) {
    $a = "$($d.Address)"
    if ($a -match ':' -and $a -notmatch '^\[') { $a = "[$a]" }
    return "http://$a/$Path"
}

function Format-Status($r) {
    $head = "$($r.Device.Name) [$($r.Device.Address)]: $(Get-StateText $r)"
    if ($r.Active -and -not $r.Error) { $limits = Get-LimitText $r; if ($limits) { $head += " ($limits)" } }
    $lines = @($head)
    if ($r.Error) { $lines += "  $($r.Error)" }
    if ((Get-StateText $r) -eq 'Mixed') {
        $on = @($r.Queues | Where-Object { $_.Enabled } | ForEach-Object Section) -join ', '
        $off = @($r.Queues | Where-Object { -not $_.Enabled } | ForEach-Object Section) -join ', '
        $lines += "  mixed: enabled $on, disabled $off - click On or Off to switch them all the same way"
    }
    if ($r.Enabled -and -not $r.Active -and -not $r.Error) {
        $lines += '  (qdisc may not be cake, or SQM failed to start - check: logread | grep SQM)'
    }
    foreach ($q in $r.Queues) {
        $line = "  queue {0,-14} iface {1,-12} enabled={2} qdisc={3} cake active={4} down={5} up={6} rtt={7}" -f $q.Section, $q.Interface, [int]$q.Enabled, $q.Qdisc, [int]$q.Active, (Format-Rate $q.Download), (Format-Rate $q.Upload), ((@("$($q.Rtt)" -split ',' | ForEach-Object { Format-OneRtt $_ } | Select-Object -Unique)) -join ' / ')
        # The phone's queue can't be active while the phone is unplugged; that's not a problem.
        if ($r.Uplink -and $r.Uplink.PhoneDev -and $q.Interface -eq $r.Uplink.PhoneDev -and -not $r.Uplink.PhoneUp) { $line += '  (phone: not connected)' }
        $lines += $line
    }
    if ($r.Steering) { $lines += "  packet steering: $(Get-SteeringText $r)" }
    $o = $r.Offload
    if ($o) {
        $onOff = { param($b) if ($b) { 'on' } else { 'off' } }
        $line = "  flow offloading: software {0}, hardware {1}" -f (& $onOff $o.Software), (& $onOff $o.Hardware)
        if ($o.Saved) { $line += " (before CAKE: software {0}, hardware {1}; restored when CAKE is turned off)" -f (& $onOff $o.SavedSoftware), (& $onOff $o.SavedHardware) }
        $lines += $line
    }
    $ag = Get-AgentFtStatus $r
    if ($ag) { $lines += "  $($ag.Text)" }
    $up = Get-UplinkStatus $r
    if ($up) { $lines += "  $($up.Text), $($up.Detail)" }
    foreach ($l in @($r.PhoneLog)) { if ($l) { $lines += "  phone-failover: $l" } }
    return $lines -join "`r`n"
}

# --- SSH key setup (interactive, asks for the device password once) -----------------------------

# A replaced device at the same address has a new SSH host key, and ssh refuses to connect to it
# (a changed key can also mean someone is impersonating the device). Show the new key's fingerprint
# and, only if the user confirms the device was replaced, forget the old key, so the connection that
# follows accepts the new one. Never done without asking.
function Confirm-ReplacedHostKey($d) {
    $argList = @('-o', 'BatchMode=yes') + (Get-SshArgs $d) + @("$($d.User)@$($d.Address)", 'exit')
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = Get-SshExe
    $psi.Arguments = ($argList | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    [void]$p.StandardOutput.ReadToEnd()
    if (-not $p.WaitForExit(20000)) { try { $p.Kill() } catch { }; return $true }
    $err = $errTask.Result
    if ($err -notmatch 'REMOTE HOST IDENTIFICATION HAS CHANGED|Host key verification failed') { return $true }

    $fp = [regex]::Match($err, 'SHA256:[A-Za-z0-9+/=]+').Value
    Write-Host ''
    Write-Host "The SSH host key of $($d.Name) ($($d.Address)) has changed." -ForegroundColor Yellow
    Write-Host 'That is expected if you replaced or reset the device. If you did not, it can mean someone'
    Write-Host 'is impersonating it, so do not continue.'
    if ($fp) { Write-Host "New key fingerprint: $fp" }
    $answer = Read-Host 'Did you replace or reset this device? Type yes to trust the new key'
    if ($answer -ne 'yes') { Write-Host 'Cancelled. The old host key was kept, nothing was changed.'; return $false }
    $keygen = Join-Path (Split-Path (Get-SshExe)) 'ssh-keygen.exe'
    $hostName = if ([int]$d.Port -eq 22) { $d.Address } else { "[$($d.Address)]:$($d.Port)" }
    & $keygen -R $hostName
    if ($LASTEXITCODE -ne 0) { throw "ssh-keygen -R $hostName failed." }
    Write-Host 'Old host key removed; the new one is accepted on the next connection.'
    return $true
}

function Install-SshKey($d) {
    $problem = Get-DeviceProblem $d
    if ($problem) { throw $problem }
    $sshDir = Join-Path $env:USERPROFILE '.ssh'
    $key = if ($Config.KeyFile) { $Config.KeyFile } else { Join-Path $sshDir 'id_ed25519' }
    if (-not (Test-Path -LiteralPath $key)) {
        if (-not (Test-Path -LiteralPath $sshDir)) { New-Item -ItemType Directory -Path $sshDir | Out-Null }
        Write-Host "Creating SSH key $key (no passphrase, so switching works without prompting)..."
        $keygen = Join-Path (Split-Path (Get-SshExe)) 'ssh-keygen.exe'
        # Windows PowerShell 5.1 drops empty native arguments, so it needs '""' to pass an empty passphrase.
        # PowerShell 7.0-7.2 drop it too; only 7.3+ (outside Legacy mode) pass '' through.
        $empty = if ($PSVersionTable.PSVersion -ge [version]'7.3' -and $PSNativeCommandArgumentPassing -ne 'Legacy') { '' } else { '""' }
        & $keygen -q -t ed25519 -N $empty -f $key
        if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen failed.' }
    }
    if (-not (Confirm-ReplacedHostKey $d)) { return }
    $pub = (Get-Content -LiteralPath "$key.pub" -Raw).Trim()
    if ($pub -match "'") { throw 'Unexpected character in public key.' }
    Write-Host "Installing public key on $($d.Name) ($($d.User)@$($d.Address)). Enter the device's password when asked."
    $remote = "mkdir -p /etc/dropbear && touch /etc/dropbear/authorized_keys && chmod 600 /etc/dropbear/authorized_keys && " +
              "(grep -qxF '$pub' /etc/dropbear/authorized_keys || echo '$pub' >> /etc/dropbear/authorized_keys) && echo KEY_OK"
    $sshArgs = Get-SshArgs $d
    if (-not $Config.KeyFile) { $sshArgs += @('-i', $key) }
    & (Get-SshExe) @sshArgs "$($d.User)@$($d.Address)" $remote
    if ($LASTEXITCODE -ne 0) { throw 'Installing the key failed.' }
    Write-Host 'Done. Testing passwordless connection...'
    $job = Start-CakeJob $d 'status'
    while (-not (Test-CakeJobDone $job)) { Start-Sleep -Milliseconds 100 }
    Write-Host (Format-Status (Complete-CakeJob $job))
}

# --- start with Windows (HKCU Run key, starts hidden in the tray) -------------------------------

$AutostartKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$AutostartName = 'CAKE Switch'

function Get-AutostartCommand {
    # conhost --headless: no console window at logon (see CakeSwitch-GUI.cmd). Kept short because
    # Windows ignores Run entries longer than 260 characters.
    $cmd = "`"$env:SystemRoot\System32\conhost.exe`" --headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`" -Action Gui -Tray"
    if ($ConfigFile -ne $DefaultConfigFile) { $cmd += " -ConfigFile `"$ConfigFile`"" }
    return $cmd
}

function Test-Autostart {
    try { return [bool](Get-ItemProperty -LiteralPath $AutostartKey -Name $AutostartName -ErrorAction Stop).$AutostartName } catch { return $false }
}

function Set-Autostart([bool]$Enable) {
    if ($Enable) {
        if (-not (Test-Path -LiteralPath $AutostartKey)) { New-Item -Path $AutostartKey -Force | Out-Null }
        Set-ItemProperty -LiteralPath $AutostartKey -Name $AutostartName -Value (Get-AutostartCommand)
    } elseif (Test-Autostart) {
        Remove-ItemProperty -LiteralPath $AutostartKey -Name $AutostartName
    }
}

# --- GUI ------------------------------------------------------------------------------------------

function Show-Gui {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    # One instance per device list: a second launch (e.g. double-click while it already runs from
    # autostart) just brings the running window to the front and exits.
    $sha = [System.Security.Cryptography.SHA1]::Create()
    $id = 'CakeSwitch-' + ([System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($ConfigFile.ToLowerInvariant()))) -replace '-', '').Substring(0, 16)
    $createdNew = $false
    $mutex = [System.Threading.Mutex]::new($true, "Local\$id", [ref]$createdNew)
    $showEvent = [System.Threading.EventWaitHandle]::new($false, [System.Threading.EventResetMode]::AutoReset, "Local\$id-show")
    if (-not $createdNew) {
        if (-not $Tray) { [void]$showEvent.Set() }
        return
    }

    # Colours for the tray dot and the Status column: blue = ON, grey = OFF, orange = error.
    $StateColors = @{
        ON    = [System.Drawing.Color]::FromArgb(0, 120, 215)
        OFF   = [System.Drawing.Color]::FromArgb(128, 128, 128)
        Error = [System.Drawing.Color]::FromArgb(240, 150, 0)
        Busy  = [System.Drawing.Color]::FromArgb(160, 160, 160)
    }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "CAKE Switch $AppVersion"
    $form.ClientSize = New-Object System.Drawing.Size(1140, 424)
    # Wide enough for the button row and the "Start with Windows" box (about x=810).
    $form.MinimumSize = New-Object System.Drawing.Size(1000, 362)
    $form.StartPosition = 'CenterScreen'
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $grid = New-Object System.Windows.Forms.DataGridView
    $grid.Location = New-Object System.Drawing.Point(12, 44)
    $grid.Size = New-Object System.Drawing.Size(1116, 250)
    $grid.Anchor = 'Top, Bottom, Left, Right'
    $grid.AllowUserToAddRows = $false
    $grid.AllowUserToResizeRows = $false
    $grid.RowHeadersVisible = $false
    $grid.SelectionMode = 'FullRowSelect'
    $grid.MultiSelect = $true
    $grid.EditMode = 'EditOnKeystrokeOrF2'
    $grid.AutoSizeColumnsMode = 'Fill'
    $grid.BackgroundColor = [System.Drawing.SystemColors]::Window
    foreach ($c in @(@('Name', 'Name', 20), @('Address', 'IP address', 16), @('User', 'User', 8), @('Port', 'Port', 6),
                     @('Interface', 'Interface', 11), @('Status', 'Status (double-click for details)', 30),
                     @('Offload', 'Global flow offloading', 25), @('AgentFt', 'Agent flowtable', 14), @('Steering', 'Packet steering', 15), @('Rtt', 'CAKE RTT', 18))) {
        $col = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
        $col.Name = $c[0]; $col.HeaderText = $c[1]; $col.FillWeight = $c[2]
        $col.SortMode = 'NotSortable'
        [void]$grid.Columns.Add($col)
    }
    foreach ($n in @('Status', 'Offload', 'AgentFt', 'Steering', 'Rtt')) { $grid.Columns[$n].ReadOnly = $true }
    # Wide enough for the whole header (a narrow column wraps it to just "Agent").
    $grid.Columns['AgentFt'].MinimumWidth = 120
    $grid.Columns['AgentFt'].Visible = $false
    $boldFont = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $grid.Columns['Status'].DefaultCellStyle.Font = $boldFont

    # Header row (only on a router with a backup WAN / phone status page): the internet source badge,
    # the Phone status button and the phone's battery line.
    $badge = New-Object System.Windows.Forms.Label
    $badge.Location = New-Object System.Drawing.Point(12, 9)
    $badge.Size = New-Object System.Drawing.Size(250, 26)
    $badge.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $badge.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $badge.ForeColor = [System.Drawing.Color]::White
    $badge.Visible = $false
    $badgeTip = New-Object System.Windows.Forms.ToolTip
    $phoneBtn = New-Object System.Windows.Forms.Button
    $phoneBtn.Text = 'Phone status'
    $phoneBtn.Location = New-Object System.Drawing.Point(272, 7)
    $phoneBtn.Size = New-Object System.Drawing.Size(110, 30)
    $phoneBtn.Visible = $false
    $phoneLabel = New-Object System.Windows.Forms.Label
    $phoneLabel.Location = New-Object System.Drawing.Point(392, 9)
    $phoneLabel.Size = New-Object System.Drawing.Size(736, 26)
    $phoneLabel.Anchor = 'Top, Left, Right'
    $phoneLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $phoneLabel.AutoEllipsis = $true
    $UplinkColors = @{
        WAN   = [System.Drawing.Color]::FromArgb(0, 128, 0)
        PHONE = [System.Drawing.Color]::FromArgb(230, 140, 0)
        DOWN  = [System.Drawing.Color]::FromArgb(200, 0, 0)
        ''    = [System.Drawing.Color]::FromArgb(128, 128, 128)
    }
    # The router's phone status page (http://<address>/cgi-bin/phonestat) is read from this PC.
    Add-Type -AssemblyName System.Net.Http
    $http = New-Object System.Net.Http.HttpClient
    $http.Timeout = [TimeSpan]::FromSeconds(5)

    $info = New-Object System.Windows.Forms.Label
    $info.Location = New-Object System.Drawing.Point(12, 300)
    $info.Size = New-Object System.Drawing.Size(1116, 34)
    $info.Anchor = 'Bottom, Left, Right'
    $info.ForeColor = [System.Drawing.Color]::DimGray
    $info.Text = 'Edit a cell (double-click or F2) to change a device''s name, IP address, user, port or SQM interface; changes are saved automatically. Interface empty = all SQM queues on that device. Select several rows to switch them together.'

    $buttons = @{}
    $x = 12
    foreach ($b in @(@('On', 'On'), @('Off', 'Off'), @('Refresh', 'Refresh all'),
                     @('Add', 'Add device'), @('Remove', 'Remove'), @('Key', 'Setup SSH key'))) {
        $btn = New-Object System.Windows.Forms.Button
        $btn.Text = $b[1]
        $btn.Location = New-Object System.Drawing.Point($x, 346)
        $btn.Size = New-Object System.Drawing.Size(100, 32)
        $btn.Anchor = 'Bottom, Left'
        $form.Controls.Add($btn)
        $buttons[$b[0]] = $btn
        $gap = 106
        if ($b[0] -eq 'Refresh') { $gap = 120 }
        $x += $gap
    }
    $autoBox = New-Object System.Windows.Forms.CheckBox
    $autoBox.Text = 'Start with Windows'
    $autoBox.AutoSize = $true
    $autoBox.Location = New-Object System.Drawing.Point(($x + 6), 342)
    $autoBox.Anchor = 'Bottom, Left'
    $form.Controls.Add($autoBox)
    (New-Object System.Windows.Forms.ToolTip).SetToolTip($autoBox, 'Start CAKE Switch when you sign in to Windows, minimized to the tray.')
    $offloadBox = New-Object System.Windows.Forms.CheckBox
    $offloadBox.Text = 'Turn offloading off with CAKE'
    $offloadBox.AutoSize = $true
    $offloadBox.Location = New-Object System.Drawing.Point(($x + 6), 364)
    $offloadBox.Anchor = 'Bottom, Left'
    $offloadBox.Checked = [bool]$Config.ManageOffload
    $form.Controls.Add($offloadBox)
    (New-Object System.Windows.Forms.ToolTip).SetToolTip($offloadBox, "Flow offloading lets traffic bypass CAKE. When ticked, turning CAKE on switches software and hardware`r`nflow offloading off, and turning CAKE off switches back on what it switched off.")
    $offloadBox.Add_CheckedChanged({
        Invoke-Safe {
            $Config.ManageOffload = $offloadBox.Checked
            Save-Config $Config
        }
    })

    # How often to re-check in the background (each check is one SSH login, logged by the router).
    $intervalChoices = @(@(15, '15 seconds'), @(30, '30 seconds'), @(60, '1 minute'), @(300, '5 minutes'),
                         @(600, '10 minutes'), @(900, '15 minutes'), @(3600, '1 hour'), @(0, 'Only at start'))
    $intervalLabel = New-Object System.Windows.Forms.Label
    $intervalLabel.Text = 'Check for changes:'
    $intervalLabel.AutoSize = $true
    $intervalLabel.Location = New-Object System.Drawing.Point(12, 394)
    $intervalLabel.Anchor = 'Bottom, Left'
    $form.Controls.Add($intervalLabel)
    $intervalBox = New-Object System.Windows.Forms.ComboBox
    $intervalBox.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    $intervalBox.Location = New-Object System.Drawing.Point(130, 390)
    $intervalBox.Size = New-Object System.Drawing.Size(120, 24)
    $intervalBox.Anchor = 'Bottom, Left'
    foreach ($c in $intervalChoices) { [void]$intervalBox.Items.Add($c[1]) }
    $form.Controls.Add($intervalBox)
    $intervalNote = New-Object System.Windows.Forms.Label
    $intervalNote.Text = 'Pointing at the tray icon (or opening its menu or this window) always checks right away.'
    $intervalNote.AutoSize = $true
    $intervalNote.ForeColor = [System.Drawing.Color]::DimGray
    $intervalNote.Location = New-Object System.Drawing.Point(262, 394)
    $intervalNote.Anchor = 'Bottom, Left'
    $form.Controls.Add($intervalNote)

    # Event handlers run inside the WinForms message loop: an exception escaping one would show .NET's
    # "unhandled exception" dialog (or close the window), so every handler goes through this.
    function Invoke-Safe([scriptblock]$Body) {
        try { & $Body } catch { [void][System.Windows.Forms.MessageBox]::Show("Error: $($_.Exception.Message)", 'CAKE Switch') }
    }

    function Add-DeviceRow($d) {
        $i = $grid.Rows.Add($d.Name, $d.Address, $d.User, "$($d.Port)", $d.Interface, '', '', '', '', '')
        # Job = running ssh job; Next = action clicked while busy, started when the job finishes.
        # State = last result (ON / OFF / Error / Enabled, not active), or Working while switching.
        # Uplink = last Get-UplinkStatus; PhoneTask = running phonestat request; Phone = its last answer;
        # HasPhone = the device has a phone status page (once seen, the button stays).
        $grid.Rows[$i].Tag = [pscustomobject]@{ Job = $null; Next = $null; Details = ''; State = ''; Limits = ''; AgentFt = $null
                                                Uplink = $null; PhoneTask = $null; Phone = $null; HasPhone = $false; QueueIfaces = ''; CheckedAt = [datetime]::MinValue }
        return $grid.Rows[$i]
    }

    function Get-RowDevice($row) {
        $v = { param($n) $c = $row.Cells[$n].Value; if ($null -eq $c) { '' } else { "$c".Trim() } }
        New-Device (& $v 'Name') (& $v 'Address') (& $v 'User') (& $v 'Port') (& $v 'Interface')
    }

    function Save-Grid {
        $Config.Devices = @($grid.Rows | ForEach-Object { Get-RowDevice $_ })
        try { Save-Config $Config } catch { [void][System.Windows.Forms.MessageBox]::Show("Could not save ${ConfigFile}: $($_.Exception.Message)", 'CAKE Switch') }
    }

    function Set-RowStatus($row, [string]$text, [System.Drawing.Color]$color, [string]$details) {
        $cell = $row.Cells['Status']
        $cell.Value = $text
        $cell.Style.ForeColor = $color
        # Keep the default (white) text on a selected row: green/red on the blue highlight is hard to read.
        $cell.ToolTipText = $details
        $row.Tag.Details = $details
    }

    # Ok = bold green (offloading active), Warn = bold orange, Error = bold red, anything else = normal text.
    function Set-CellLevel($cell, [string]$level) {
        switch ($level) {
            'Ok'    { $cell.Style.Font = $boldFont; $cell.Style.ForeColor = [System.Drawing.Color]::FromArgb(0, 128, 0) }
            'Warn'  { $cell.Style.Font = $boldFont; $cell.Style.ForeColor = $StateColors.Error }
            'Error' { $cell.Style.Font = $boldFont; $cell.Style.ForeColor = [System.Drawing.Color]::FromArgb(200, 0, 0) }
            default { $cell.Style.Font = $null; $cell.Style.ForeColor = [System.Drawing.Color]::Empty }
        }
    }

    # The Agent flowtable column, shown only while some device has one (see Get-AgentFtStatus).
    function Update-AgentFtColumn {
        $show = [bool]@($grid.Rows | Where-Object { $_.Tag -and $_.Tag.AgentFt }).Count
        if ($grid.Columns['AgentFt'].Visible -ne $show) { $grid.Columns['AgentFt'].Visible = $show }
    }

    # Ask the device for /cgi-bin/phonestat in the background (finished in Update-PhoneRow).
    function Start-PhoneCheck($row, $d) {
        if ($row.Tag.PhoneTask -or -not $d.Address) { return }
        try { $row.Tag.PhoneTask = $http.GetStringAsync((Get-DeviceUrl $d 'cgi-bin/phonestat')) } catch { $row.Tag.PhoneTask = $null }
    }

    function Update-PhoneRow($row) {
        $t = $row.Tag.PhoneTask
        if (-not $t -or -not $t.IsCompleted) { return }
        $row.Tag.PhoneTask = $null
        $p = $null
        if ($t.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
            try { $j = $t.Result | ConvertFrom-Json; if ($null -ne $j.ok) { $p = $j } } catch { }
        } else { $null = $t.Exception }   # observe the error (404 on an AP, timeout)
        $row.Tag.Phone = $p
        if ($p) { $row.Tag.HasPhone = $true }
    }

    function Open-PhoneStatus {
        $row = Get-HeaderRow 'Phone'
        if ($row) { Start-Process (Get-DeviceUrl (Get-RowDevice $row) 'phone.html') }
    }

    # The row the header shows: the first one with a backup WAN (Uplink) or with a phone page (Phone).
    function Get-HeaderRow([string]$What) {
        foreach ($row in $grid.Rows) {
            if (-not $row.Tag) { continue }
            if ($What -eq 'Phone' -and $row.Tag.HasPhone) { return $row }
            if ($What -eq 'Uplink' -and $row.Tag.Uplink) { return $row }
        }
        return $null
    }

    function Update-Header {
        $ur = Get-HeaderRow 'Uplink'
        if ($ur) {
            $u = $ur.Tag.Uplink
            $text = $u.Text; $kind = $u.Kind; $tip = "$($u.Text): $($u.Detail)"
            if ("$($ur.Tag.State)" -eq 'Error') { $text = 'Internet: ? (router not reachable)'; $kind = ''; $tip = 'The last check of the router failed.' }
            if ($badge.Text -ne $text) { $badge.Text = $text }
            if ($badge.BackColor -ne $UplinkColors[$kind]) { $badge.BackColor = $UplinkColors[$kind] }
            if ($badge.Tag -ne $tip) { $badge.Tag = $tip; $badgeTip.SetToolTip($badge, $tip) }
        }
        if ($badge.Visible -ne [bool]$ur) { $badge.Visible = [bool]$ur }
        $pr = Get-HeaderRow 'Phone'
        if ($phoneBtn.Visible -ne [bool]$pr) { $phoneBtn.Visible = [bool]$pr }
        $ptext = ''; $pwarn = $false
        if ($pr) {
            $sum = Get-PhoneSummary $pr.Tag.Phone
            if ($sum) { $ptext = $sum.Text; $pwarn = $sum.Warn } else { $ptext = 'Phone status page not answering' }
        }
        if ($ur -and $ur.Tag.Uplink.Detail) { $ptext = if ($ptext) { "$ptext     ($($ur.Tag.Uplink.Detail))" } else { "($($ur.Tag.Uplink.Detail))" } }
        if ($phoneLabel.Text -ne $ptext) { $phoneLabel.Text = $ptext }
        $pc = if ($pwarn) { $StateColors.Error } else { [System.Drawing.SystemColors]::ControlText }
        if ($phoneLabel.ForeColor -ne $pc) { $phoneLabel.ForeColor = $pc; $phoneLabel.Font = $(if ($pwarn) { $boldFont } else { $form.Font }) }
    }

    function Start-Row($row, [string]$verb, [switch]$Quiet) {
        Start-PhoneCheck $row (Get-RowDevice $row)
        if ($row.Tag.Job) { if (-not $Quiet) { $row.Tag.Next = $verb }; return }
        $d = Get-RowDevice $row
        # Quiet = background status check: keep showing the last status instead of 'Working...'.
        if (-not $Quiet) { Set-RowStatus $row 'Working...' $StateColors.Busy '' }
        if ($verb -ne 'status') { $row.Tag.State = 'Working' }
        $row.Tag.Job = Start-CakeJob $d $verb
    }

    function Start-Selected([string]$verb) {
        if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
        $rows = @($grid.SelectedRows)
        if ($rows.Count -eq 0 -and $grid.CurrentRow) { $rows = @($grid.CurrentRow) }
        if ($rows.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('Select a device first.', 'CAKE Switch'); return }
        foreach ($r in $rows) { Start-Row $r $verb }
    }

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 200
    $timer.Add_Tick({
        foreach ($row in $grid.Rows) {
            try { Update-PhoneRow $row } catch { }
            $job = $row.Tag.Job
            if (-not $job -or -not (Test-CakeJobDone $job)) { continue }
            $row.Tag.Job = $null
            # No message boxes in here: this runs every 200 ms. Errors go into the row's status instead.
            try {
                try { $r = Complete-CakeJob $job } catch { $r = [pscustomobject]@{ Device = $job.Device; Active = $false; Enabled = $false; Error = $_.Exception.Message; Queues = @(); Offload = $null; Steering = $null; AgentFt = $null } }
                $state = Get-StateText $r
                $limits = if ($state -eq 'ON') { Get-LimitText $r } else { '' }
                $row.Tag.Limits = $limits
                $text = if ($r.Error) { "Error: $($r.Error)" } elseif ($state -eq 'ON') { if ($limits) { "CAKE is ON ($limits)" } else { 'CAKE is ON' } } elseif ($state -eq 'OFF') { 'CAKE is OFF' } elseif ($state -eq 'Mixed') { 'CAKE is MIXED (some queues on, some off) - click On or Off' } else { $state }
                $color = switch ($state) {
                    'ON' { $StateColors.ON }
                    'OFF' { $StateColors.OFF }
                    default { $StateColors.Error }
                }
                Set-RowStatus $row $text $color (Format-Status $r)
                if (-not $r.Error) {
                    $offText = Get-OffloadText $r
                    $row.Cells['Offload'].Value = $offText
                    Set-CellLevel $row.Cells['Offload'] $(if ($offText -eq 'hw') { 'Ok' } else { '' })
                    $row.Cells['Steering'].Value = Get-SteeringText $r
                    $row.Cells['Rtt'].Value = Get-RttText $r
                    $ag = Get-AgentFtStatus $r
                    $row.Tag.AgentFt = $ag
                    $cell = $row.Cells['AgentFt']
                    if ($ag) {
                        $cell.Value = $ag.Short
                        $cell.ToolTipText = $ag.Text
                        Set-CellLevel $cell $ag.Level
                    } else { $cell.Value = ''; $cell.ToolTipText = ''; Set-CellLevel $cell '' }
                    $row.Tag.Uplink = Get-UplinkStatus $r
                    $ifs = @($r.Queues | ForEach-Object { $_.Interface } | Where-Object { $_ -and $_ -ne '-' } | Select-Object -Unique) -join ', '
                    if ($row.Tag.QueueIfaces -ne $ifs) { $row.Tag.QueueIfaces = $ifs; $grid.InvalidateCell($row.Cells['Interface']) }
                }
                $row.Tag.State = $state
                $row.Tag.CheckedAt = Get-Date
                if ($row.Tag.Next) {
                    $verb = $row.Tag.Next
                    $row.Tag.Next = $null
                    Start-Row $row $verb
                }
            } catch {
                $row.Tag.Next = $null
                $row.Tag.State = 'Error'
                try { $row.Cells['Status'].Value = "Error: $($_.Exception.Message)" } catch { }
            }
        }
        try { Update-AgentFtColumn } catch { }
        try { Update-Header } catch { }
        try { Update-Tray } catch { }
        try { if ($showEvent.WaitOne(0)) { Show-Window } } catch { }
    })

    # An empty Interface (= switch all SQM queues) shows which interfaces that is, e.g. "all: lan1, usb0",
    # in grey. Only the display: the saved value stays empty, and editing starts from the empty value.
    $grid.Add_CellFormatting({
        param($s, $e)
        try {
            if ($e.RowIndex -lt 0 -or $grid.Columns[$e.ColumnIndex].Name -ne 'Interface' -or "$($e.Value)".Trim()) { return }
            $tag = $grid.Rows[$e.RowIndex].Tag
            $e.Value = if ($tag -and $tag.QueueIfaces) { "all: $($tag.QueueIfaces)" } else { 'all' }
            $e.CellStyle.ForeColor = [System.Drawing.Color]::Gray
            $e.FormattingApplied = $true
        } catch { }
    })
    $grid.Add_EditingControlShowing({
        param($s, $e)
        try {
            $c = $grid.CurrentCell
            if ($c -and $grid.Columns[$c.ColumnIndex].Name -eq 'Interface' -and -not "$($c.Value)".Trim()) { $e.Control.Text = '' }
        } catch { }
    })
    $grid.Add_CellValidating({
        param($s, $e)
        # Also fires whenever the current cell changes or the grid loses focus; only check real edits.
        if (-not $grid.IsCurrentCellInEditMode) { return }
        $name = $grid.Columns[$e.ColumnIndex].Name
        $problem = Get-FieldProblem $name ("$($e.FormattedValue)".Trim())
        if ($problem) {
            $e.Cancel = $true
            [void][System.Windows.Forms.MessageBox]::Show($problem, 'CAKE Switch')
        }
    })
    $grid.Add_CellEndEdit({
        param($s, $e)
        Invoke-Safe {
            $row = $grid.Rows[$e.RowIndex]
            Save-Grid
            $col = $grid.Columns[$e.ColumnIndex].Name
            if (@('Address', 'User', 'Port', 'Interface') -contains $col -and (Get-RowDevice $row).Address) { Start-Row $row 'status' }
        }
    })
    $grid.Add_CellDoubleClick({
        param($s, $e)
        Invoke-Safe {
            if ($e.RowIndex -lt 0 -or $e.ColumnIndex -lt 0) { return }
            if ($grid.Columns[$e.ColumnIndex].Name -eq 'Status') {
                $t = $grid.Rows[$e.RowIndex].Tag.Details
                if ($t) { [void][System.Windows.Forms.MessageBox]::Show($t, 'CAKE Switch - details') }
            } else {
                [void]$grid.BeginEdit($true)
            }
        }
    })

    $buttons['On'].Add_Click({ Invoke-Safe { Start-Selected 'on' } })
    $buttons['Off'].Add_Click({ Invoke-Safe { Start-Selected 'off' } })
    $buttons['Refresh'].Add_Click({
        Invoke-Safe {
            if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
            foreach ($r in $grid.Rows) { Start-Row $r 'status' }
        }
    })
    $buttons['Add'].Add_Click({
        Invoke-Safe {
            if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
            $row = Add-DeviceRow (New-Device "Device $($grid.Rows.Count + 1)" '')
            Save-Grid
            $grid.ClearSelection()
            $grid.CurrentCell = $row.Cells['Address']
            [void]$grid.BeginEdit($true)
        }
    })
    $buttons['Remove'].Add_Click({
        Invoke-Safe {
            if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
            $rows = @($grid.SelectedRows)
            if ($rows.Count -eq 0 -and $grid.CurrentRow) { $rows = @($grid.CurrentRow) }
            if ($rows.Count -eq 0) { return }
            $names = ($rows | ForEach-Object { (Get-RowDevice $_).Name }) -join ', '
            if ([System.Windows.Forms.MessageBox]::Show("Remove $names from the list?`n(Nothing is changed on the device.)", 'CAKE Switch', 'YesNo') -eq 'Yes') {
                foreach ($r in $rows) { $grid.Rows.Remove($r) }
                Save-Grid
            }
        }
    })
    $buttons['Key'].Add_Click({
        Invoke-Safe {
            if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
            $row = $grid.CurrentRow
            if (-not $row) { [void][System.Windows.Forms.MessageBox]::Show('Select a device first.', 'CAKE Switch'); return }
            $d = Get-RowDevice $row
            $problem = Get-DeviceProblem $d
            if ($problem) { [void][System.Windows.Forms.MessageBox]::Show($problem, 'CAKE Switch'); return }
            # Password prompts need a real console, so run the setup in its own window.
            $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$ScriptPath`"", '-Action', 'SetupKey',
                        '-Router', $d.Address, '-User', $d.User, '-Port', "$($d.Port)", '-ConfigFile', "`"$ConfigFile`"")
            Start-Process powershell.exe -ArgumentList $psArgs
        }
    })

    # --- tray icon: shows the state of the first device in the list ("the main one") ---------------

    # Hollow = only a ring (used for "checking/switching", so it can't be mistaken for OFF's grey dot).
    # Question = a white "?" on the dot: the state shown hasn't been checked for a while.
    function New-DotIcon([System.Drawing.Color]$Color, [switch]$Hollow, [switch]$Question) {
        $bmp = New-Object System.Drawing.Bitmap -ArgumentList 32, 32
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $brush = New-Object System.Drawing.SolidBrush -ArgumentList $Color
        if ($Hollow) {
            $ring = New-Object System.Drawing.Pen -ArgumentList $Color, 6
            $g.DrawEllipse($ring, 5, 5, 22, 22)
            $ring.Dispose()
        } else {
            $g.FillEllipse($brush, 1, 1, 30, 30)   # no border
        }
        if ($Question) {
            # Drawn as an outline that is filled and also stroked, which makes it extra bold.
            $fmt = New-Object System.Drawing.StringFormat
            $fmt.Alignment = [System.Drawing.StringAlignment]::Center
            $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
            $path = New-Object System.Drawing.Drawing2D.GraphicsPath
            $path.AddString('?', (New-Object System.Drawing.FontFamily -ArgumentList 'Segoe UI'), [int][System.Drawing.FontStyle]::Bold, 22,
                            (New-Object System.Drawing.RectangleF -ArgumentList 0, 1, 32, 32), $fmt)
            $qPen = New-Object System.Drawing.Pen -ArgumentList ([System.Drawing.Color]::White), 1.2
            $qPen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
            $g.FillPath([System.Drawing.Brushes]::White, $path)
            $g.DrawPath($qPen, $path)
            $qPen.Dispose(); $path.Dispose(); $fmt.Dispose()
        }
        $brush.Dispose(); $g.Dispose()
        return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    }
    $icons = @{
        ON      = New-DotIcon $StateColors.ON
        OFF     = New-DotIcon $StateColors.OFF
        Error   = New-DotIcon $StateColors.Error
        Unknown = New-DotIcon $StateColors.Busy -Hollow
        'ON?'    = New-DotIcon $StateColors.ON -Question
        'OFF?'   = New-DotIcon $StateColors.OFF -Question
        'Error?' = New-DotIcon $StateColors.Error -Question
    }
    # After this many seconds without a fresh status from the main device, its dot gets a "?".
    $StaleSeconds = 15
    # Mutable state shared by the handlers (assigning a plain variable inside a handler would only
    # create a local copy).
    $ui = @{ TrayKey = ''; Exiting = $false; Done = $false; HintShown = $false; Syncing = $false; LastCheck = [datetime]::MinValue }

    $notify = New-Object System.Windows.Forms.NotifyIcon
    $notify.Icon = $icons.Unknown
    $notify.Text = 'CAKE Switch'

    function Get-MainRow { if ($grid.Rows.Count -gt 0) { return $grid.Rows[0] } else { return $null } }

    function Update-Tray {
        $row = Get-MainRow
        $name = ''; $state = ''
        if ($row) { $name = "$($row.Cells['Name'].Value)".Trim(); $state = "$($row.Tag.State)" }
        $key = switch ($state) { 'ON' { 'ON' } 'OFF' { 'OFF' } 'Error' { 'Error' } 'Enabled, not active' { 'Error' } 'Mixed' { 'Error' } default { 'Unknown' } }
        # Runs every 200 ms (status timer), so the "?" appears on time without a timer of its own.
        if ($key -ne 'Unknown' -and ((Get-Date) - $row.Tag.CheckedAt).TotalSeconds -ge $StaleSeconds) { $key = $key + '?' }
        # Several lines; NotifyIcon.Text allows at most 63 characters in total. Dropped first when it's
        # too long: the click hint, then the limits.
        $net = if ($row -and $row.Tag.Uplink) { "$($row.Tag.Uplink.Text)" } else { '' }
        $head = ''; $lim = ''; $hint = ''
        if (-not $row) { $head = 'CAKE Switch - no devices' } else {
            switch ($state) {
                'ON' { $head = "${name}: CAKE ON"; $lim = "$($row.Tag.Limits)"; $hint = 'Click to turn off' }
                'OFF' { $head = "${name}: CAKE OFF"; $hint = 'Click to turn on' }
                'Working' { $head = "${name}: switching..." }
                '' { $head = "${name}: checking..." }
                'Mixed' { $head = "${name}: CAKE MIXED"; $hint = 'Click to open the window' }
                default { $head = "${name}: $state"; $hint = 'Click to open the window' }
            }
        }
        $join = { param($parts) (@($parts | Where-Object { $_ }) -join "`n") }
        $tip = & $join @($head, $net, $lim, $hint)
        if ($tip.Length -gt 63) { $tip = & $join @($head, $net, $lim) }
        if ($tip.Length -gt 63) { $tip = & $join @($head, $net) }
        if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
        if ($ui.TrayKey -eq "$key|$tip") { return }
        $ui.TrayKey = "$key|$tip"
        $notify.Icon = $icons[$key]
        $notify.Text = $tip
        $form.Icon = $icons[$key]
    }

    # Re-read the state in the background (no 'Working...'), e.g. after another PC switched CAKE.
    # -All: every device (when the window is visible), otherwise only the main one.
    function Update-Quietly([switch]$All) {
        $rows = if ($All) { @($grid.Rows) } else { @(Get-MainRow) }
        foreach ($row in $rows) {
            if ($row -and (Get-RowDevice $row).Address) { Start-Row $row 'status' -Quiet }
        }
        $ui.LastCheck = Get-Date
    }

    function Show-Window {
        if (-not $form.Visible) { Update-Quietly -All }
        $form.Show()
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { $form.WindowState = 'Normal' }
        $form.Activate()
    }

    function Start-Main([string]$verb) {
        $row = Get-MainRow
        if (-not $row) { return }
        if ($grid.IsCurrentCellInEditMode -and -not $grid.EndEdit()) { return }
        Start-Row $row $verb
        Update-Tray
    }

    function Exit-App {
        if ($ui.Done) { return }
        $ui.Done = $true
        $ui.Exiting = $true
        $timer.Stop(); $poll.Stop(); $uplinkPoll.Stop()
        $notify.Visible = $false
        $notify.Dispose()
        try { $form.Close() } catch { }
        try { $mutex.ReleaseMutex() } catch { }
        $appContext.ExitThread()
    }

    # The "Start with Windows" checkbox and tray menu item both show and change the Run entry.
    function Sync-Autostart {
        $ui.Syncing = $true
        try { $on = Test-Autostart; $autoBox.Checked = $on; $miAuto.Checked = $on } finally { $ui.Syncing = $false }
    }
    function Switch-Autostart([bool]$Enable) {
        if ($ui.Syncing) { return }
        try { Set-Autostart $Enable } finally { Sync-Autostart }
    }

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $miOn = $menu.Items.Add('Turn on')
    $miOff = $menu.Items.Add('Turn off')
    $miRefresh = $menu.Items.Add('Refresh')
    $miPhone = $menu.Items.Add('Phone status')
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $miAuto = New-Object System.Windows.Forms.ToolStripMenuItem -ArgumentList 'Start with Windows'
    [void]$menu.Items.Add($miAuto)
    $miOpen = $menu.Items.Add('Open window')
    $miExit = $menu.Items.Add('Exit')
    $menu.Add_Opening({
        Invoke-Safe {
            $row = Get-MainRow
            $name = if ($row) { "$($row.Cells['Name'].Value)".Trim() } else { '' }
            $miOn.Text = if ($name) { "Turn on ($name)" } else { 'Turn on' }
            $miOff.Text = if ($name) { "Turn off ($name)" } else { 'Turn off' }
            foreach ($mi in @($miOn, $miOff, $miRefresh)) { $mi.Enabled = [bool]$row }
            $miPhone.Visible = [bool](Get-HeaderRow 'Phone')
            Sync-Autostart
        }
    })
    $miAuto.Add_Click({ Invoke-Safe { Switch-Autostart (-not $miAuto.Checked) } })
    $autoBox.Add_CheckedChanged({ Invoke-Safe { Switch-Autostart $autoBox.Checked } })
    $miOn.Add_Click({ Invoke-Safe { Start-Main 'on' } })
    $miOff.Add_Click({ Invoke-Safe { Start-Main 'off' } })
    $miRefresh.Add_Click({ Invoke-Safe { Start-Main 'status' } })
    $miOpen.Add_Click({ Invoke-Safe { Show-Window } })
    $miPhone.Add_Click({ Invoke-Safe { Open-PhoneStatus } })
    $phoneBtn.Add_Click({ Invoke-Safe { Open-PhoneStatus } })
    $miExit.Add_Click({ Invoke-Safe { Exit-App } })
    $notify.ContextMenuStrip = $menu
    # Left-click switches the main device: ON -> off, OFF -> on. While its state is unknown or an
    # error, the click opens the window instead so the problem can be seen.
    function Switch-MainByClick {
        $row = Get-MainRow
        if (-not $row) { Show-Window; return }
        if ($row.Tag.State -eq 'Working') { return }   # already switching: ignore extra clicks
        switch ("$($row.Tag.State)") {
            'ON' { Start-Main 'off' }
            'OFF' { Start-Main 'on' }
            default { Show-Window }
        }
    }
    $notify.Add_MouseClick({
        param($s, $e)
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Invoke-Safe { Switch-MainByClick } }
    })

    # Follow changes made elsewhere (another PC running CAKE Switch, LuCI): re-check every
    # CheckInterval seconds (all devices while the window is open, else the main one; 0 = never in the
    # background), and right away when the mouse moves over the tray icon or its menu opens, so the
    # tooltip and menu aren't out of date.
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Add_Tick({ try { Update-Quietly -All:$form.Visible } catch { } })
    function Set-CheckInterval([int]$Seconds) {
        $poll.Stop()
        if ($Seconds -gt 0) { $poll.Interval = $Seconds * 1000; $poll.Start() }
    }
    $sel = 7   # Only at start
    for ($i = 0; $i -lt $intervalChoices.Count; $i++) { if ($intervalChoices[$i][0] -eq [int]$Config.CheckInterval) { $sel = $i } }
    $intervalBox.SelectedIndex = $sel
    $intervalBox.Add_SelectedIndexChanged({
        Invoke-Safe {
            $sec = $intervalChoices[$intervalBox.SelectedIndex][0]
            if ([int]$Config.CheckInterval -eq $sec) { return }
            $Config.CheckInterval = $sec
            Save-Config $Config
            Set-CheckInterval $sec
        }
    })
    # A failover should show up without a manual Refresh: while the background check is off or slower
    # than 30 s, routers with a backup WAN are still re-checked every 30 s.
    $uplinkPoll = New-Object System.Windows.Forms.Timer
    $uplinkPoll.Interval = 30000
    $uplinkPoll.Add_Tick({
        try {
            $ci = [int]$Config.CheckInterval
            if ($ci -gt 0 -and $ci -le 30) { return }
            foreach ($row in $grid.Rows) { if ($row.Tag.Uplink -and (Get-RowDevice $row).Address) { Start-Row $row 'status' -Quiet } }
        } catch { }
    })
    $notify.Add_MouseMove({
        try { if (((Get-Date) - $ui.LastCheck).TotalSeconds -ge 3) { Update-Quietly } } catch { }
    })
    $menu.Add_Opening({ try { Update-Quietly } catch { } })

    foreach ($d in $Config.Devices) { [void](Add-DeviceRow $d) }
    $form.Controls.AddRange(@($badge, $phoneBtn, $phoneLabel, $grid, $info))
    $form.Add_Shown({ try { $grid.ClearSelection() } catch { } })
    # Minimising or closing the window only hides it; the app keeps running in the tray until Exit.
    $form.Add_Resize({
        if ($form.WindowState -eq [System.Windows.Forms.FormWindowState]::Minimized) { $form.Hide() }
    })
    $form.Add_FormClosing({
        param($s, $e)
        if ($grid.IsCurrentCellInEditMode) { try { [void]$grid.EndEdit() } catch { } }
        if (-not $ui.Exiting -and $e.CloseReason -eq [System.Windows.Forms.CloseReason]::UserClosing) {
            $e.Cancel = $true
            $form.Hide()
            if (-not $ui.HintShown) {
                $ui.HintShown = $true
                $notify.ShowBalloonTip(4000, 'CAKE Switch', 'Still running in the notification area. Right-click the icon to switch CAKE or to exit.', [System.Windows.Forms.ToolTipIcon]::Info)
            }
        }
    })
    $form.Add_FormClosed({ try { Exit-App } catch { } })   # e.g. Windows shutting down

    # If autostart is on but its entry points at a script that no longer exists (the folder was moved),
    # point it here. Entries that point at another existing copy (e.g. the installed one, while a
    # test copy runs) are left alone.
    try {
        if (Test-Autostart) {
            $current = "$((Get-ItemProperty -LiteralPath $AutostartKey -Name $AutostartName).$AutostartName)"
            $m = [regex]::Match($current, '-File\s+"([^"]+)"')
            if ($m.Success -and -not (Test-Path -LiteralPath $m.Groups[1].Value)) { Set-Autostart $true }
        }
    } catch { }
    Sync-Autostart
    foreach ($r in $grid.Rows) { Start-Row $r 'status' }
    $timer.Start()
    Set-CheckInterval ([int]$Config.CheckInterval)
    $uplinkPoll.Start()
    Update-Tray
    $notify.Visible = $true
    # An ApplicationContext (instead of ShowDialog) lets the window be hidden without ending the app.
    $appContext = New-Object System.Windows.Forms.ApplicationContext
    if (-not $Tray) { Show-Window }
    [System.Windows.Forms.Application]::Run($appContext)
}

# --- command line ---------------------------------------------------------------------------------

function Get-TargetDevices {
    if ($Router) { return @(New-Device $Router $Router $User $Port $Interface) }
    if (-not $Device) {
        if ($Action -in @('Status', 'List') -or $Config.Devices.Count -eq 1) { return $Config.Devices }
        throw "Several devices are configured; choose with -Device <name> (wildcards allowed, -Device * for all). Devices: $(($Config.Devices | ForEach-Object Name) -join ', ')"
    }
    $found = @($Config.Devices | Where-Object { $d = $_; @($Device | Where-Object { $d.Name -like $_ -or $d.Address -like $_ }).Count -gt 0 })
    if ($found.Count -eq 0) { throw "No saved device matches '$($Device -join ', ')'. Devices: $(($Config.Devices | ForEach-Object Name) -join ', ')" }
    return $found
}

switch ($Action) {
    'Version' { Write-Output "CAKE Switch $AppVersion" }
    'Gui' { Show-Gui }
    'List' {
        Get-TargetDevices | Format-Table Name, Address, User, Port, Interface -AutoSize | Out-String -Width 200 | Write-Output
    }
    'SetupKey' {
        $targets = @(Get-TargetDevices)
        if ($targets.Count -ne 1) { throw 'SetupKey works on one device at a time.' }
        Install-SshKey $targets[0]
    }
    default {
        $jobs = @(Get-TargetDevices | ForEach-Object { Start-CakeJob $_ $Action.ToLower() })
        while (@($jobs | Where-Object { -not (Test-CakeJobDone $_) }).Count -gt 0) { Start-Sleep -Milliseconds 100 }
        $failed = $false
        foreach ($j in $jobs) {
            $r = Complete-CakeJob $j
            Write-Output (Format-Status $r)
            if ($r.Error) { $failed = $true }
        }
        if ($failed) { exit 1 }
    }
}
