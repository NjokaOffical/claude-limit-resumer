# Claude Limit Resumer
# Watches the Claude desktop app's Code chats. When a chat is cut off by a usage
# limit, it waits until the limit resets and then sends that chat your phrase.
#
#   LimitResumer.ps1                     open the window and watch
#   LimitResumer.ps1 -Status             list the chats and exit
#   LimitResumer.ps1 -Rehearse <chat>    type the phrase into a chat, then erase it
#   LimitResumer.ps1 -SendNow <chat>     send the phrase to a chat right now
param(
    [switch]$Status,
    [string]$Rehearse,
    [string]$SendNow,
    [switch]$Library
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Web.Extensions, System.Windows.Forms, System.Drawing

if (-not ('LimitResumer.Native' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace LimitResumer {
public static class Native {
    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr extra; }
    [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public UNION u; }

    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);

    public static uint LastInputTick() {
        LASTINPUTINFO i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        GetLastInputInfo(ref i); return i.dwTime;
    }
    public static double IdleSeconds() { return unchecked((uint)Environment.TickCount - LastInputTick()) / 1000.0; }

    // The lock screen runs on a desktop that ordinary programs may not open.
    public static bool IsLocked() {
        IntPtr d = OpenInputDesktop(0, false, 1);
        if (d == IntPtr.Zero) return true;
        CloseDesktop(d); return false;
    }
    public static void KeepAwake(bool on) { SetThreadExecutionState(on ? 0x80000003u : 0x80000000u); }
    public static bool IsForeground(IntPtr h) { return GetForegroundWindow() == h; }

    public static bool Activate(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9);
        if (GetForegroundWindow() == h) return true;
        uint pid; uint front = GetWindowThreadProcessId(GetForegroundWindow(), out pid); uint me = GetCurrentThreadId();
        bool joined = front != 0 && front != me && AttachThreadInput(me, front, true);
        BringWindowToTop(h); SetForegroundWindow(h);
        if (joined) AttachThreadInput(me, front, false);
        return GetForegroundWindow() == h;
    }
    static INPUT Key(ushort vk, ushort scan, uint flags) {
        INPUT i = new INPUT(); i.type = 1; i.u.ki.wVk = vk; i.u.ki.wScan = scan; i.u.ki.dwFlags = flags; return i;
    }
    static void Send(List<INPUT> l) { SendInput((uint)l.Count, l.ToArray(), Marshal.SizeOf(typeof(INPUT))); }
    public static void TypeText(string s) {
        List<INPUT> l = new List<INPUT>();
        foreach (char c in s) { l.Add(Key(0, c, 4)); l.Add(Key(0, c, 6)); }
        Send(l);
    }
    public static void Press(ushort vk, bool ctrl) {
        List<INPUT> l = new List<INPUT>();
        if (ctrl) l.Add(Key(0x11, 0, 0));
        l.Add(Key(vk, 0, 0)); l.Add(Key(vk, 0, 2));
        if (ctrl) l.Add(Key(0x11, 0, 2));
        Send(l);
    }
}}
'@
}

# ---------------------------------------------------------------- settings, log

$script:Here = $PSScriptRoot
$script:SettingsPath = Join-Path $script:Here 'settings.json'
$script:LogPath = Join-Path $script:Here 'log.txt'
$script:LogBox = $null
$script:MaxTries = 3
$script:Json = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$script:Json.MaxJsonLength = [int]::MaxValue
$script:Json.RecursionLimit = 2000

function Read-Settings {
    $s = [ordered]@{
        phrase       = 'My usage limit was hit and cut you off, but it has reset now, so please find where you stopped and resume from there.'
        delaySeconds = 20   # wait this long after the reset time
        idleSeconds  = 8    # never type while someone is using the keyboard or mouse
        maxLateHours = 12   # leave chats alone if their limit reset longer ago than this
        askShortcut  = $true   # offer a desktop shortcut until it is answered
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        $saved = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in @($s.Keys)) { if ($null -ne $saved.$k) { $s[$k] = $saved.$k } }
    }
    $s
}

function Save-Settings($Settings) {
    [IO.File]::WriteAllText($script:SettingsPath, ($Settings | ConvertTo-Json), (New-Object Text.UTF8Encoding $false))
}

function Write-Log([string]$Text) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Text
    try { [IO.File]::AppendAllText($script:LogPath, $line + "`r`n") } catch { }
    if ($script:LogBox) { $script:LogBox.AppendText($line + "`r`n") } else { Write-Host $line }
}

# ------------------------------------------------------- finding cut-off chats

function ConvertFrom-UnixSeconds([double]$Seconds) {
    [DateTimeOffset]::FromUnixTimeSeconds([long]$Seconds).LocalDateTime
}

# Reads a transcript from the end (they can be hundreds of MB) and returns the
# last thing that settles the chat's state:
#   limit  = Claude was cut off    reply = Claude answered    prompt = someone wrote to it
function Get-LastEvent([string]$Path) {
    $none = [pscustomobject]@{ Kind = 'none'; ResetsAt = $null; LimitType = ''; At = '' }
    $stream = New-Object IO.FileStream($Path, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        $size = $stream.Length
        foreach ($window in 2MB, 16MB, 128MB) {
            $start = [Math]::Max([long]0, $size - $window)
            $buffer = New-Object byte[] ([int]($size - $start))
            [void]$stream.Seek($start, 'Begin')
            $got = 0
            while ($got -lt $buffer.Length) {
                $n = $stream.Read($buffer, $got, $buffer.Length - $got)
                if ($n -le 0) { break }
                $got += $n
            }
            $lines = [Text.Encoding]::UTF8.GetString($buffer, 0, $got).Split("`n")
            $first = if ($start -gt 0) { 1 } else { 0 }   # the first line may be cut in half
            for ($i = $lines.Length - 1; $i -ge $first; $i--) {
                $line = $lines[$i]
                if (-not ($line.Contains('"type":"assistant"') -or $line.Contains('"promptSource":"'))) { continue }
                try { $row = $script:Json.DeserializeObject($line) } catch { continue }
                if ($row -isnot [Collections.IDictionary] -or $row['isSidechain']) { continue }
                if ($row['type'] -eq 'assistant') {
                    if ($row['apiError'] -eq 'usage_limit_reached') {
                        $info = $null
                        if ($row['apiErrorParams']) { $info = $row['apiErrorParams']['rate_limit_info'] }
                        if (-not $info -or -not $info['resetsAt']) { continue }
                        return [pscustomobject]@{
                            Kind = 'limit'; ResetsAt = ConvertFrom-UnixSeconds $info['resetsAt']
                            LimitType = [string]$info['rateLimitType']; At = [string]$row['timestamp']
                        }
                    }
                    if ($row['isApiErrorMessage']) { continue }
                    return [pscustomobject]@{ Kind = 'reply'; ResetsAt = $null; LimitType = ''; At = [string]$row['timestamp'] }
                }
                # 'system' prompts are background notices, not a person or the app resuming the chat
                if ($row['type'] -eq 'user' -and $row['promptSource'] -and $row['promptSource'] -ne 'system') {
                    return [pscustomobject]@{ Kind = 'prompt'; ResetsAt = $null; LimitType = ''; At = [string]$row['timestamp'] }
                }
            }
            if ($start -eq 0) { break }
        }
        $none
    } finally { $stream.Dispose() }
}

function Get-ChatRecordFolders {
    "$env:APPDATA\Claude\claude-code-sessions"
    "$env:LOCALAPPDATA\Claude-Data\*\claude-code-sessions"
    "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Roaming\Claude\claude-code-sessions"
    "$env:LOCALAPPDATA\Packages\Claude_*\LocalCache\Local\Claude-Data\*\claude-code-sessions"
}

function Find-Transcript([string]$CliId, [string]$Folder) {
    $config = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $projects = Join-Path $config 'projects'
    $guess = Join-Path $projects (($Folder -replace '[^A-Za-z0-9]', '-') + "\$CliId.jsonl")
    if (Test-Path -LiteralPath $guess) { return $guess }
    $found = Get-ChildItem -Path "$projects\*\$CliId.jsonl" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $found.FullName }
}

$script:RecordCache = @{}
$script:EventCache = @{}

function Get-Chats {
    $chats = @{}
    foreach ($folder in Get-ChatRecordFolders) {
        foreach ($file in Get-ChildItem -Path "$folder\*\*\local_*.json" -ErrorAction SilentlyContinue) {
            $stamp = $file.LastWriteTimeUtc.Ticks
            $cached = $script:RecordCache[$file.FullName]
            if (-not $cached -or $cached.Stamp -ne $stamp) {
                try { $r = $script:Json.DeserializeObject([IO.File]::ReadAllText($file.FullName)) } catch { continue }
                $cached = @{ Stamp = $stamp; Id = $r['sessionId']; Cli = $r['cliSessionId']; Title = $r['title']
                             Folder = $r['cwd']; Archived = [bool]$r['isArchived']; Active = [double]$r['lastActivityAt'] }
                $script:RecordCache[$file.FullName] = $cached
            }
            if ($cached.Archived -or -not $cached.Cli) { continue }
            if (-not $chats[$cached.Id] -or $chats[$cached.Id].Active -lt $cached.Active) { $chats[$cached.Id] = $cached }
        }
    }
    foreach ($c in $chats.Values) {
        $path = Find-Transcript $c.Cli $c.Folder
        if (-not $path) { continue }
        $info = Get-Item -LiteralPath $path
        $stamp = "$($info.Length)/$($info.LastWriteTimeUtc.Ticks)"
        $seen = $script:EventCache[$path]
        if (-not $seen -or $seen.Stamp -ne $stamp) {
            try { $seen = @{ Stamp = $stamp; Event = Get-LastEvent $path } } catch { continue }
            $script:EventCache[$path] = $seen
        }
        [pscustomobject]@{ Id = $c.Id; Title = $c.Title; Transcript = $path; Event = $seen.Event }
    }
}

# What to do about one chat right now: none, wait, send, old or gaveup.
# $Tries maps "chat|reset time" to @{ Count; NextAt }.
function Get-Decision($Chat, $Settings, [hashtable]$Tries, [datetime]$Now) {
    if ($Chat.Event.Kind -ne 'limit') { return 'none' }
    $reset = $Chat.Event.ResetsAt
    if ($Now -lt $reset.AddSeconds($Settings.delaySeconds)) { return 'wait' }
    if ($Now -gt $reset.AddHours($Settings.maxLateHours)) { return 'old' }
    $t = $Tries["$($Chat.Id)|$($reset.Ticks)"]
    if ($t) {
        if ($t.Count -ge $script:MaxTries) { return 'gaveup' }
        if ($Now -lt $t.NextAt) { return 'wait' }
    }
    'send'
}

# ------------------------------------------------------------ typing in a chat

$script:UIA = [System.Windows.Automation.AutomationElement]

function New-Condition($Property, $Value) { New-Object System.Windows.Automation.PropertyCondition($Property, $Value) }

function Get-ElementValue($Element) {
    try { $Element.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { '' }
}

# A Claude window holds several pages: the app's own frame, the chat, and maybe a browser
# pane, in no fixed order. True if one of them is this exact chat.
function Test-ShowsChat([string[]]$Addresses, [string]$ChatId) {
    $pattern = '^https://claude\.ai/.*' + [regex]::Escape($ChatId) + '(?![0-9a-zA-Z-])'
    @($Addresses | Where-Object { $_ -match $pattern }).Count -gt 0
}

# The Claude window that has this exact chat open, or nothing.
function Find-ChatWindow([string]$ChatId) {
    $ids = @(Get-Process -Name claude -ErrorAction SilentlyContinue | ForEach-Object Id)
    $windows = $script:UIA::RootElement.FindAll('Children', (New-Condition $script:UIA::ClassNameProperty 'Chrome_WidgetWin_1'))
    foreach ($w in $windows) {
        try {
            if ($ids -notcontains $w.Current.ProcessId) { continue }
            $pages = $w.FindAll('Descendants', (New-Condition $script:UIA::AutomationIdProperty 'RootWebArea'))
            if (Test-ShowsChat @($pages | ForEach-Object { Get-ElementValue $_ }) $ChatId) { return $w }
        } catch { }
    }
}

# The chat's message box. With several on screen (split view), only the focused one counts.
function Find-MessageBox($Window) {
    $edits = $Window.FindAll('Descendants', (New-Condition $script:UIA::ControlTypeProperty ([System.Windows.Automation.ControlType]::Edit)))
    $boxes = @($edits | Where-Object { $_.Current.ClassName -match 'ProseMirror' -and $_.Current.Name -eq 'Prompt' })
    if ($boxes.Count -eq 1) { return $boxes[0] }
    $boxes | Where-Object { $_.Current.HasKeyboardFocus } | Select-Object -First 1
}

function Format-Text([string]$Text) { ($Text -replace '[\s\u00A0\u200B\uFEFF]+', ' ').Trim() }

function Wait-Until([double]$Seconds, [scriptblock]$Test) {
    $end = (Get-Date).AddSeconds($Seconds)
    while ($true) {
        $r = & $Test
        if ($r) { return $r }
        if ((Get-Date) -ge $end) { return $null }
        if ($script:LogBox) { [System.Windows.Forms.Application]::DoEvents() }
        Start-Sleep -Milliseconds 250
    }
}

# Opens the chat, types the phrase and presses Enter. Enter is pressed only when the
# right chat is open, its message box has the focus, and the box holds exactly the phrase,
# so it can never answer a permission prompt or land in another window.
function Send-Phrase([string]$ChatId, [string]$Phrase, [switch]$EraseInstead, [scriptblock]$StillNeeded) {
    if ([LimitResumer.Native]::IsLocked()) { return 'the screen is locked' }
    Start-Process "claude://claude.ai/epitaxy/$ChatId"
    $window = Wait-Until 20 { Find-ChatWindow $ChatId }
    if (-not $window) { return 'the chat did not open' }
    $box = Wait-Until 10 { Find-MessageBox $window }
    if (-not $box) { return 'no message box found (the chat may be asking something)' }
    $handle = [IntPtr]$window.Current.NativeWindowHandle
    if (-not (Wait-Until 5 { [LimitResumer.Native]::Activate($handle) })) { return 'the Claude window would not come to the front' }
    $box.SetFocus()
    $ready = { [LimitResumer.Native]::IsForeground($handle) -and $box.Current.HasKeyboardFocus }
    if (-not (Wait-Until 3 $ready)) { return 'the message box did not take the focus' }
    if (Format-Text (Get-ElementValue $box)) { return 'the message box already holds an unsent draft' }
    if ($StillNeeded -and -not (& $StillNeeded)) { return 'already resumed' }

    [LimitResumer.Native]::TypeText($Phrase)
    $want = Format-Text $Phrase
    $typed = Wait-Until 4 { (Format-Text (Get-ElementValue $box)) -ceq $want }
    $safe = (& $ready) -and (Find-ChatWindow $ChatId)
    if ($EraseInstead -or -not $typed -or -not $safe) {
        if (& $ready) { [LimitResumer.Native]::Press(0x41, $true); [LimitResumer.Native]::Press(0x08, $false) }
        if ($typed -and $safe) { return 'rehearsed' }
        return 'the phrase did not arrive in the message box intact'
    }
    [LimitResumer.Native]::Press(0x0D, $false)
    if (Wait-Until 6 { -not (Format-Text (Get-ElementValue $box)) }) { return 'sent' }
    'Enter did not send the message'
}

# ------------------------------------------------------------------- watching

$script:Tries = @{}
$script:OwnInput = [uint32]0

function Test-ComputerFree($Settings) {
    if ([LimitResumer.Native]::IsLocked()) { return $false }
    # the program's own typing does not count as someone using the computer
    if ($script:OwnInput -and [LimitResumer.Native]::LastInputTick() -eq $script:OwnInput) { return $true }
    [LimitResumer.Native]::IdleSeconds() -ge $Settings.idleSeconds
}

function Resume-Chat($Chat, $Settings) {
    $key = "$($Chat.Id)|$($Chat.Event.ResetsAt.Ticks)"
    $cutAt = $Chat.Event.At
    $path = $Chat.Transcript
    $still = { $e = Get-LastEvent $path; $e.Kind -eq 'limit' -and $e.At -eq $cutAt }.GetNewClosure()
    try { $result = Send-Phrase $Chat.Id $Settings.phrase -StillNeeded $still } catch { $result = "error: $($_.Exception.Message)" }
    $script:OwnInput = [LimitResumer.Native]::LastInputTick()
    if ($result -eq 'already resumed') { Write-Log "$($Chat.Title): already resumed, nothing sent"; return }

    if ($result -eq 'sent' -and (Wait-Until 20 { -not (& $still) })) {
        Write-Log "$($Chat.Title): sent `"$($Settings.phrase)`""
        return
    }
    if ($result -eq 'sent') { $result = 'sent, but it has not shown up in the chat yet' }
    $count = 1
    if ($script:Tries[$key]) { $count = $script:Tries[$key].Count + 1 }
    $script:Tries[$key] = @{ Count = $count; NextAt = (Get-Date).AddSeconds(60) }
    Write-Log "$($Chat.Title): try $count of $($script:MaxTries) failed: $result"
}

function Get-StatusText($Chat, [string]$Decision) {
    if ($Chat.Event.Kind -ne 'limit') { return 'fine' }
    $kind = if ($Chat.Event.LimitType -eq 'five_hour') { '5-hour limit' } elseif ($Chat.Event.LimitType -like 'seven_day*') { 'weekly limit' } else { 'usage limit' }
    $when = $Chat.Event.ResetsAt.ToString('ddd h:mm tt')
    switch ($Decision) {
        'wait'   { "cut off by the $kind, resets $when" }
        'send'   { "$kind has reset, sending" }
        'old'    { "cut off by the $kind long ago ($when), left alone" }
        'gaveup' { "gave up after $($script:MaxTries) tries, see the log" }
    }
}

function Get-ShortcutPath { Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude Limit Resumer.lnk' }

function New-Shortcut([string]$Path) {
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($Path)
    $link.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $link.Arguments = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $script:Here 'LimitResumer.ps1')`""
    $link.WorkingDirectory = $script:Here
    $link.IconLocation = (Join-Path $script:Here 'icon.ico') + ',0'
    $link.Description = 'Resumes Claude chats after a usage limit resets'
    $link.WindowStyle = 7   # keeps the console from flashing up
    $link.Save()
}

function Show-Window($Settings) {
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Claude Limit Resumer'
    $form.ClientSize = New-Object Drawing.Size(640, 430)
    $form.MinimumSize = New-Object Drawing.Size(480, 360)
    $form.Font = New-Object Drawing.Font('Segoe UI', 10)
    $form.StartPosition = 'CenterScreen'
    $icon = Join-Path $script:Here 'icon.ico'
    if (Test-Path -LiteralPath $icon) { $form.Icon = New-Object Drawing.Icon($icon) }

    # Asked inside the window rather than in a pop-up, so watching goes on while it waits.
    $hasShortcut = Test-Path -LiteralPath (Get-ShortcutPath)
    $ask = New-Object System.Windows.Forms.Panel
    $ask.Dock = 'Top'; $ask.Height = 46; $ask.BackColor = [Drawing.Color]::FromArgb(221, 238, 246)
    $ask.Size = New-Object Drawing.Size(640, 46)
    $question = New-Object System.Windows.Forms.Label
    $question.Text = 'Want a shortcut to this on your desktop?'
    $question.SetBounds(12, 12, 380, 24)
    $yes = New-Object System.Windows.Forms.Button
    $yes.Text = 'Yes, add it'; $yes.SetBounds(406, 8, 106, 30); $yes.Anchor = 'Top,Right'; $yes.UseVisualStyleBackColor = $true
    $no = New-Object System.Windows.Forms.Button
    $no.Text = 'No thanks'; $no.SetBounds(522, 8, 106, 30); $no.Anchor = 'Top,Right'; $no.UseVisualStyleBackColor = $true
    $ask.Controls.AddRange(@($question, $yes, $no))
    $main = New-Object System.Windows.Forms.Panel
    $main.Size = New-Object Drawing.Size(640, 430); $main.Dock = 'Fill'

    # the way back for anyone who said no, or deleted the shortcut
    $later = New-Object System.Windows.Forms.LinkLabel
    $later.Text = 'Add desktop shortcut'; $later.TextAlign = 'TopRight'
    $later.SetBounds(428, 12, 200, 22); $later.Anchor = 'Top,Right'

    $label = New-Object System.Windows.Forms.Label
    $label.Text = 'Phrase to send when the limit resets:'
    $label.SetBounds(12, 12, 400, 22)

    $phrase = New-Object System.Windows.Forms.TextBox
    $phrase.Text = $Settings.phrase
    $phrase.SetBounds(12, 36, 500, 26); $phrase.Anchor = 'Top,Left,Right'

    $button = New-Object System.Windows.Forms.Button
    $button.SetBounds(522, 34, 106, 30); $button.Anchor = 'Top,Right'

    $state = New-Object System.Windows.Forms.Label
    $state.SetBounds(12, 74, 616, 24); $state.Anchor = 'Top,Left,Right'
    $state.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)

    $list = New-Object System.Windows.Forms.ListView
    $list.View = 'Details'; $list.FullRowSelect = $true; $list.HeaderStyle = 'Nonclickable'
    $list.SetBounds(12, 104, 616, 160); $list.Anchor = 'Top,Left,Right'
    [void]$list.Columns.Add('Cut-off chat', 250); [void]$list.Columns.Add('What happens next', 345)

    $log = New-Object System.Windows.Forms.TextBox
    $log.Multiline = $true; $log.ReadOnly = $true; $log.ScrollBars = 'Vertical'
    $log.Font = New-Object Drawing.Font('Consolas', 9)
    $log.SetBounds(12, 274, 616, 144); $log.Anchor = 'Top,Bottom,Left,Right'

    $main.Controls.AddRange(@($label, $later, $phrase, $button, $state, $list, $log))
    $form.Controls.AddRange(@($main, $ask))
    $ask.Visible = $Settings.askShortcut -and -not $hasShortcut
    $later.Visible = -not $Settings.askShortcut -and -not $hasShortcut
    if ($Settings.askShortcut -and -not $hasShortcut) { $form.ClientSize = New-Object Drawing.Size(640, 476) }
    $script:LogBox = $log
    $script:Watching = $true
    $script:Busy = $false

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 5000

    $setWatching = {
        param([bool]$On)
        $script:Watching = $On
        $button.Text = if ($On) { 'Stop' } else { 'Start' }
        [LimitResumer.Native]::KeepAwake($On)
        if (-not $On) { $state.Text = 'Stopped. No chat will be messaged.'; $list.Items.Clear() }
    }

    $tick = {
        if ($script:Busy -or -not $script:Watching) { return }
        $script:Busy = $true
        try {
            $chats = @(Get-Chats)
            $rows = @(); $due = @(); $next = $null
            foreach ($c in $chats) {
                $d = Get-Decision $c $Settings $script:Tries (Get-Date)
                if ($d -eq 'none' -or $d -eq 'old') { continue }
                $rows += , @($c.Title, (Get-StatusText $c $d))
                if ($d -eq 'send') { $due += $c }
                if ($d -eq 'wait' -and (-not $next -or $c.Event.ResetsAt -lt $next)) { $next = $c.Event.ResetsAt }
            }
            $list.BeginUpdate(); $list.Items.Clear()
            foreach ($r in $rows) { [void]$list.Items.Add((New-Object System.Windows.Forms.ListViewItem(, [string[]]$r))) }
            $list.EndUpdate()

            if ($due.Count) {
                if (-not $Settings.phrase) { $state.Text = 'A limit has reset, but the phrase is empty. Type one above.' }
                elseif ([LimitResumer.Native]::IsLocked()) { $state.Text = 'A limit has reset, but the screen is locked. Waiting for it to be unlocked.' }
                elseif (-not (Test-ComputerFree $Settings)) { $state.Text = 'A limit has reset. Waiting until nobody is typing.' }
                else {
                    foreach ($c in $due) {
                        if (-not $script:Watching -or -not (Test-ComputerFree $Settings)) { break }
                        $state.Text = "Sending to: $($c.Title)"
                        [System.Windows.Forms.Application]::DoEvents()
                        Resume-Chat $c $Settings
                    }
                }
            }
            elseif ($next) { $state.Text = "$($rows.Count) cut off. Sending soon after $($next.ToString('ddd h:mm tt'))." }
            else { $state.Text = "Watching $($chats.Count) chats. None is waiting for a reset." }
        }
        catch { Write-Log "Problem while checking: $($_.Exception.Message)" }
        finally { $script:Busy = $false }
    }

    $phrase.Add_TextChanged({ $Settings.phrase = $phrase.Text.Trim(); try { Save-Settings $Settings } catch { } })
    $answer = {
        param([bool]$Add)
        if ($Add) {
            try { New-Shortcut (Get-ShortcutPath); Write-Log 'Added a shortcut to the desktop.' }
            catch { Write-Log "Could not add the shortcut: $($_.Exception.Message)"; return }
        }
        $ask.Visible = $false
        $later.Visible = -not $Add
        $Settings.askShortcut = $false
        try { Save-Settings $Settings } catch { }
    }
    $yes.Add_Click({ & $answer $true })
    $no.Add_Click({ & $answer $false })
    $later.Add_LinkClicked({ & $answer $true })
    $button.Add_Click({ & $setWatching (-not $script:Watching); if ($script:Watching) { & $tick } })
    $timer.Add_Tick($tick)
    $form.Add_Shown({ $phrase.Select(0, 0); [void]$button.Focus(); & $setWatching $true; Write-Log 'Started watching.'; & $tick; $timer.Start() })
    $form.Add_FormClosing({ $script:Watching = $false; $timer.Stop(); [LimitResumer.Native]::KeepAwake($false); Write-Log 'Closed.' })
    [void]$form.ShowDialog()
}

# ----------------------------------------------------------------------- start

if ($Library) { return }
$settings = Read-Settings

if ($Status) {
    $chats = @(Get-Chats)
    foreach ($c in $chats) { '{0,-52} {1}' -f $c.Title, (Get-StatusText $c (Get-Decision $c $settings @{} (Get-Date))) }
    "$($chats.Count) chats"
    return
}
if ($Rehearse) { Send-Phrase $Rehearse $settings.phrase -EraseInstead; return }
if ($SendNow) { Send-Phrase $SendNow $settings.phrase; return }

$first = $false
$mutex = New-Object Threading.Mutex($true, 'Local\ClaudeLimitResumer', [ref]$first)
if (-not $first) {
    [void][System.Windows.Forms.MessageBox]::Show('Claude Limit Resumer is already running.', 'Claude Limit Resumer')
    return
}
try { Show-Window $settings } finally { $mutex.ReleaseMutex() }
