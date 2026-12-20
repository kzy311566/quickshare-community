# Quick Share (kuaixiang) Windows input injector helper.
#
# Resident PowerShell 5.1 process. Reads one JSON command per line from stdin,
# writes one JSON result per line to stdout, flushes immediately.
#
# Supported commands (see apps/desktop/input-map.mjs):
#   {"k":"ping"}
#   {"k":"screen"}
#   {"k":"move","x":0.1,"y":0.2}
#   {"k":"button","b":0,"down":true}
#   {"k":"wheel","dx":0,"dy":120}
#   {"k":"key","code":"KeyA","down":true,"mods":{"ctrl":false,"alt":false,"shift":false,"meta":false}}
#   {"k":"text","t":"hello"}
#   {"k":"quit"}
#
# All comments/strings in this file are ASCII on purpose: Windows PowerShell 5.1
# reads BOM-less scripts as ANSI, so non-ASCII here would be garbled.
# UTF-8 is only used for the stdin/stdout pipes, configured below.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

# Use UTF-8 streams directly instead of Console.InputEncoding/OutputEncoding:
# when Electron spawns us with redirected pipes the console code page is not
# necessarily UTF-8, which would garble Chinese text commands. Streams are
# independent of the console code page and work with windowsHide.
$utf8 = [System.Text.UTF8Encoding]::new($false)
$stdin = [System.IO.StreamReader]::new([Console]::OpenStandardInput(), $utf8)
$stdout = [System.IO.StreamWriter]::new([Console]::OpenStandardOutput(), $utf8)
$stdout.AutoFlush = $true

$script:DownVK = New-Object 'System.Collections.Generic.HashSet[int]'
$script:VKMap = @{
    'KeyA' = 0x41; 'KeyB' = 0x42; 'KeyC' = 0x43; 'KeyD' = 0x44; 'KeyE' = 0x45; 'KeyF' = 0x46
    'KeyG' = 0x47; 'KeyH' = 0x48; 'KeyI' = 0x49; 'KeyJ' = 0x4A; 'KeyK' = 0x4B; 'KeyL' = 0x4C
    'KeyM' = 0x4D; 'KeyN' = 0x4E; 'KeyO' = 0x4F; 'KeyP' = 0x50; 'KeyQ' = 0x51; 'KeyR' = 0x52
    'KeyS' = 0x53; 'KeyT' = 0x54; 'KeyU' = 0x55; 'KeyV' = 0x56; 'KeyW' = 0x57; 'KeyX' = 0x58
    'KeyY' = 0x59; 'KeyZ' = 0x5A
    'Digit0' = 0x30; 'Digit1' = 0x31; 'Digit2' = 0x32; 'Digit3' = 0x33; 'Digit4' = 0x34
    'Digit5' = 0x35; 'Digit6' = 0x36; 'Digit7' = 0x37; 'Digit8' = 0x38; 'Digit9' = 0x39
    'Numpad0' = 0x60; 'Numpad1' = 0x61; 'Numpad2' = 0x62; 'Numpad3' = 0x63; 'Numpad4' = 0x64
    'Numpad5' = 0x65; 'Numpad6' = 0x66; 'Numpad7' = 0x67; 'Numpad8' = 0x68; 'Numpad9' = 0x69
    'NumpadMultiply' = 0x6A; 'NumpadAdd' = 0x6B; 'NumpadSubtract' = 0x6D
    'NumpadDecimal' = 0x6E; 'NumpadDivide' = 0x6F
    'F1' = 0x70; 'F2' = 0x71; 'F3' = 0x72; 'F4' = 0x73; 'F5' = 0x74; 'F6' = 0x75
    'F7' = 0x76; 'F8' = 0x77; 'F9' = 0x78; 'F10' = 0x79; 'F11' = 0x7A; 'F12' = 0x7B
    'Enter' = 0x0D; 'NumpadEnter' = 0x0D; 'Escape' = 0x1B; 'Tab' = 0x09; 'Space' = 0x20
    'Backspace' = 0x08; 'Delete' = 0x2E; 'Insert' = 0x2D
    'Home' = 0x24; 'End' = 0x23; 'PageUp' = 0x21; 'PageDown' = 0x22
    'ArrowLeft' = 0x25; 'ArrowUp' = 0x26; 'ArrowRight' = 0x27; 'ArrowDown' = 0x28
    'ShiftLeft' = 0xA0; 'ShiftRight' = 0xA1
    'ControlLeft' = 0xA2; 'ControlRight' = 0xA3
    'AltLeft' = 0xA4; 'AltRight' = 0xA5
    'MetaLeft' = 0x5B; 'MetaRight' = 0x5C
    'CapsLock' = 0x14; 'NumLock' = 0x90; 'ScrollLock' = 0x91
    'PrintScreen' = 0x2C; 'Pause' = 0x13; 'ContextMenu' = 0x5D
    'Minus' = 0xBD; 'Equal' = 0xBB; 'BracketLeft' = 0xDB; 'BracketRight' = 0xDD
    'Backslash' = 0xDC; 'Semicolon' = 0xBA; 'Quote' = 0xDE; 'Backquote' = 0xC0
    'Comma' = 0xBC; 'Period' = 0xBE; 'Slash' = 0xBF
    'IntlBackslash' = 0xE2; 'IntlRo' = 0xE1; 'IntlYen' = 0xDC
}
$script:ExtendedCodes = @{
    'Insert' = $true; 'Delete' = $true; 'Home' = $true; 'End' = $true
    'PageUp' = $true; 'PageDown' = $true
    'ArrowLeft' = $true; 'ArrowUp' = $true; 'ArrowRight' = $true; 'ArrowDown' = $true
    'NumpadEnter' = $true; 'NumpadDivide' = $true; 'NumLock' = $true
    'ControlRight' = $true; 'AltRight' = $true; 'PrintScreen' = $true; 'ContextMenu' = $true
    'MetaLeft' = $true; 'MetaRight' = $true
}
$script:ModVK = @{ 'ctrl' = 0xA2; 'alt' = 0xA4; 'shift' = 0xA0; 'meta' = 0x5B }

$csharp = @'
using System;
using System.Runtime.InteropServices;

public static class QSInject
{
    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public uint mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Explicit)]
    public struct INPUTUNION
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT
    {
        public uint type;
        public INPUTUNION u;
    }

    public const uint INPUT_MOUSE = 0;
    public const uint INPUT_KEYBOARD = 1;

    public const uint MOUSEEVENTF_MOVE = 0x0001;
    public const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    public const uint MOUSEEVENTF_LEFTUP = 0x0004;
    public const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    public const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    public const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    public const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    public const uint MOUSEEVENTF_WHEEL = 0x0800;
    public const uint MOUSEEVENTF_HWHEEL = 0x1000;
    public const uint MOUSEEVENTF_ABSOLUTE = 0x8000;
    public const uint MOUSEEVENTF_VIRTUALDESK = 0x4000;

    public const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    public const uint KEYEVENTF_KEYUP = 0x0002;
    public const uint KEYEVENTF_UNICODE = 0x0004;
    public const uint KEYEVENTF_SCANCODE = 0x0008;

    [DllImport("user32.dll", SetLastError = true)]
    public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetCursorPos(int X, int Y);

    [DllImport("user32.dll")]
    public static extern int GetSystemMetrics(int nIndex);

    [DllImport("user32.dll")]
    public static extern uint MapVirtualKey(uint uCode, uint uMapType);

    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();

    [DllImport("user32.dll")]
    public static extern bool SetProcessDpiAwarenessContext(IntPtr value);

    static QSInject()
    {
        // Per-monitor v2 (-4) keeps GetSystemMetrics/SendInput in physical pixels.
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); }
        catch { try { SetProcessDPIAware(); } catch { } }
    }

    private static void Send(INPUT[] inputs)
    {
        if (inputs == null || inputs.Length == 0) return;
        uint sent = SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT)));
        if (sent != (uint)inputs.Length)
        {
            throw new Exception("SendInput failed, win32error=" + Marshal.GetLastWin32Error());
        }
    }

    private static INPUT Mouse(uint flags, int dx, int dy, uint data)
    {
        INPUT inp = new INPUT();
        inp.type = INPUT_MOUSE;
        inp.u.mi.dx = dx;
        inp.u.mi.dy = dy;
        inp.u.mi.mouseData = data;
        inp.u.mi.dwFlags = flags;
        return inp;
    }

    public static int PrimaryWidth() { return GetSystemMetrics(0); }
    public static int PrimaryHeight() { return GetSystemMetrics(1); }
    public static int VirtualX() { return GetSystemMetrics(76); }
    public static int VirtualY() { return GetSystemMetrics(77); }
    public static int VirtualWidth() { return GetSystemMetrics(78); }
    public static int VirtualHeight() { return GetSystemMetrics(79); }

    // Absolute move inside the virtual desktop. px/py are physical pixels with
    // the primary monitor at (0,0), which is what Electron reports.
    public static void MoveToPixel(int px, int py)
    {
        int vx = VirtualX();
        int vy = VirtualY();
        int vw = VirtualWidth();
        int vh = VirtualHeight();
        if (vw <= 1) vw = PrimaryWidth();
        if (vh <= 1) vh = PrimaryHeight();
        if (vw < 2) vw = 2;
        if (vh < 2) vh = 2;

        int ax = (int)Math.Round((px - vx) * 65535.0 / (vw - 1));
        int ay = (int)Math.Round((py - vy) * 65535.0 / (vh - 1));
        if (ax < 0) ax = 0; if (ax > 65535) ax = 65535;
        if (ay < 0) ay = 0; if (ay > 65535) ay = 65535;

        INPUT inp = Mouse(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
            ax, ay, 0);
        Send(new INPUT[] { inp });
        // Belt and braces: absolute SendInput is the event source, SetCursorPos
        // guarantees the visible cursor ends up on the requested pixel.
        SetCursorPos(px, py);
    }

    public static void MoveNormalized(double nx, double ny)
    {
        if (nx < 0) nx = 0; if (nx > 1) nx = 1;
        if (ny < 0) ny = 0; if (ny > 1) ny = 1;
        int w = PrimaryWidth();
        int h = PrimaryHeight();
        if (w < 2) w = 2;
        if (h < 2) h = 2;
        int px = (int)Math.Round(nx * (w - 1));
        int py = (int)Math.Round(ny * (h - 1));
        MoveToPixel(px, py);
    }

    public static void MouseButton(int button, bool down)
    {
        uint flags;
        if (button == 1) flags = down ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_RIGHTUP;
        else if (button == 2) flags = down ? MOUSEEVENTF_MIDDLEDOWN : MOUSEEVENTF_MIDDLEUP;
        else flags = down ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_LEFTUP;
        Send(new INPUT[] { Mouse(flags, 0, 0, 0) });
    }

    public static void Wheel(int dx, int dy)
    {
        // One SendInput record can only carry one axis; split into two events.
        if (dy != 0) Send(new INPUT[] { Mouse(MOUSEEVENTF_WHEEL, 0, 0, unchecked((uint)dy)) });
        if (dx != 0) Send(new INPUT[] { Mouse(MOUSEEVENTF_HWHEEL, 0, 0, unchecked((uint)dx)) });
    }

    public static void Key(ushort vk, bool extended, bool down)
    {
        int scan = (int)MapVirtualKey((uint)vk, 0);
        uint flags = KEYEVENTF_SCANCODE;
        if (extended) flags |= KEYEVENTF_EXTENDEDKEY;
        if (!down) flags |= KEYEVENTF_KEYUP;
        INPUT inp = new INPUT();
        inp.type = INPUT_KEYBOARD;
        inp.u.ki.wVk = 0;
        inp.u.ki.wScan = (ushort)(scan & 0xFF);
        inp.u.ki.dwFlags = flags;
        Send(new INPUT[] { inp });
    }

    public static void UnicodeChar(char c)
    {
        INPUT down = new INPUT();
        down.type = INPUT_KEYBOARD;
        down.u.ki.wVk = 0;
        down.u.ki.wScan = (ushort)c;
        down.u.ki.dwFlags = KEYEVENTF_UNICODE;
        INPUT up = down;
        up.u.ki.dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP;
        Send(new INPUT[] { down, up });
    }

    public static void Text(string text)
    {
        if (text == null) return;
        foreach (char c in text) UnicodeChar(c);
    }
}
'@

try {
    Add-Type -TypeDefinition $csharp -Language CSharp
} catch {
    $err = $_.Exception.Message
    $init = @{ ok = $false; error = ('helper init failed: ' + $err) } | ConvertTo-Json -Compress
    $stdout.WriteLine($init)
    $stdout.Flush()
    exit 1
}

function Send-KeyVK {
    param([int]$vk, [bool]$down, [bool]$extended = $false)
    if ($down -and $script:DownVK.Contains($vk)) { return }
    if (-not $down -and -not $script:DownVK.Contains($vk)) { return }
    [QSInject]::Key([uint16]$vk, $extended, $down)
    if ($down) { [void]$script:DownVK.Add($vk) } else { [void]$script:DownVK.Remove($vk) }
}

function Send-KeyCommand {
    param([string]$code, [bool]$down, $mods)

    $vk = $script:VKMap[$code]
    if ($null -eq $vk) {
        throw ('unsupported key code: ' + $code)
    }
    $extended = [bool]$script:ExtendedCodes[$code]
    $modExtended = @{ 'ctrl' = $false; 'alt' = $false; 'shift' = $false; 'meta' = $true }

    if ($down) {
        foreach ($m in @('ctrl', 'alt', 'shift', 'meta')) {
            $want = $false
            if ($null -ne $mods) { $want = [bool]$mods.$m }
            if ($want) {
                $mvk = [int]$script:ModVK[$m]
                Send-KeyVK -vk $mvk -down $true -extended ([bool]$modExtended[$m])
            }
        }
        Send-KeyVK -vk ([int]$vk) -down $true -extended $extended
    } else {
        Send-KeyVK -vk ([int]$vk) -down $false -extended $extended
        foreach ($m in @('ctrl', 'alt', 'shift', 'meta')) {
            $want = $false
            if ($null -ne $mods) { $want = [bool]$mods.$m }
            if ($want) {
                $mvk = [int]$script:ModVK[$m]
                Send-KeyVK -vk $mvk -down $false -extended ([bool]$modExtended[$m])
            }
        }
    }
}

function Write-Result {
    param([hashtable]$payload)
    $line = $payload | ConvertTo-Json -Compress -Depth 4
    $stdout.WriteLine($line)
}

$running = $true
while ($running) {
    $line = $stdin.ReadLine()
    if ($null -eq $line) { break }
    $line = $line.Trim()
    if ($line.Length -eq 0) { continue }
    $cmd = $null

    try {
        $cmd = $line | ConvertFrom-Json
        $k = [string]$cmd.k
        $payload = @{ ok = $true }

        switch ($k) {
            'ping' {
                $payload.v = 1
            }
            'screen' {
                $payload.width = [QSInject]::PrimaryWidth()
                $payload.height = [QSInject]::PrimaryHeight()
                $payload.virtualX = [QSInject]::VirtualX()
                $payload.virtualY = [QSInject]::VirtualY()
                $payload.virtualWidth = [QSInject]::VirtualWidth()
                $payload.virtualHeight = [QSInject]::VirtualHeight()
            }
            'move' {
                [QSInject]::MoveNormalized([double]$cmd.x, [double]$cmd.y)
            }
            'button' {
                [QSInject]::MouseButton([int]$cmd.b, [bool]$cmd.down)
            }
            'wheel' {
                [QSInject]::Wheel([int]$cmd.dx, [int]$cmd.dy)
            }
            'key' {
                Send-KeyCommand -code ([string]$cmd.code) -down ([bool]$cmd.down) -mods $cmd.mods
            }
            'text' {
                [QSInject]::Text([string]$cmd.t)
            }
            'quit' {
                $running = $false
            }
            default {
                throw ('unknown command: ' + $k)
            }
        }

        if ($cmd.id -ne $null) { $payload.id = $cmd.id }
        if ($running) { Write-Result -payload $payload }
    } catch {
        $msg = $_.Exception.Message
        $payload = @{ ok = $false; error = [string]$msg }
        if ($null -ne $cmd -and $cmd.id -ne $null) { $payload.id = $cmd.id }
        Write-Result -payload $payload
        $cmd = $null
    }
}

# Release anything still held so we never leave modifiers/buttons stuck down.
try {
    foreach ($vk in @($script:DownVK)) {
        [QSInject]::Key([uint16]$vk, $false, $false)
    }
} catch {
}
exit 0
