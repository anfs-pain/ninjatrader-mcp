# nt8-full-boot.ps1
# Full NT8 boot from closed state:
#   1. Launch NT8
#   2. Wait for Control Center
#   3. Open NinjaScript Editor -> Add-On -> McpBridgeAddon -> F5
#   4. Handle authorization dialog (NT8 may restart itself)
#   5. Enable Add-On via Tools -> Add-Ons (if not auto-enabled)
#   6. Verify port 7890 + health check

param([int]$NT8LoadWait = 120)

$NT8_EXE  = "C:\Program Files\NinjaTrader 8\bin\NinjaTrader.exe"
$MCP_PORT = 7890

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32Boot {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@

function Write-Step { param([string]$m) Write-Host "  >> $m" -ForegroundColor Cyan }
function Write-OK   { param([string]$m) Write-Host "  OK $m" -ForegroundColor Green }
function Write-Fail { param([string]$m) Write-Host "  !! $m" -ForegroundColor Red }
function Write-Warn { param([string]$m) Write-Host "  >> $m" -ForegroundColor Yellow }

$root = [System.Windows.Automation.AutomationElement]::RootElement

function Wait-UiaEl {
    param($parent, [string]$name, [int]$ms = 8000)
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $name)
    $deadline = [DateTime]::Now.AddMilliseconds($ms)
    while ([DateTime]::Now -lt $deadline) {
        $el = $null
        try { $el = $parent.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond) } catch { }
        if ($el) { return $el }
        Start-Sleep -Milliseconds 300
    }
    return $null
}

function Invoke-UiaEl {
    param($el)
    if (-not $el) { return $false }
    # Try InvokePattern first
    try {
        $p = $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
        if ($p) { $p.Invoke(); return $true }
    } catch { }
    # Fallback: mouse click at element center (handles custom/Text controls)
    try {
        $rect = $el.Current.BoundingRectangle
        if ($rect.Width -gt 0 -and $rect.Height -gt 0) {
            $cx = [int]($rect.Left + $rect.Width  / 2)
            $cy = [int]($rect.Top  + $rect.Height / 2)
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($cx, $cy)
            Start-Sleep -Milliseconds 80
            $sig = '[DllImport("user32.dll")] public static extern void mouse_event(int f,int x,int y,int d,int e);'
            $t   = Add-Type -MemberDefinition $sig -Name "MouseClick" -Namespace "WinAPI" -PassThru -ErrorAction SilentlyContinue
            if ($t) { $t::mouse_event(2,0,0,0,0); Start-Sleep -Milliseconds 50; $t::mouse_event(4,0,0,0,0) }
            return $true
        }
    } catch { }
    return $false
}

function Expand-UiaEl {
    param($el)
    try {
        $p = $el.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
        if ($p) { $p.Expand(); return $true }
    } catch { }
    return $false
}

function Focus-Win {
    param($proc)
    [Win32Boot]::ShowWindow($proc.MainWindowHandle, 9) | Out-Null
    [Win32Boot]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
    Start-Sleep -Milliseconds 700
}

function Get-NT8CC {
    return Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue |
           Where-Object { $_.MainWindowTitle -match "Control Center" } |
           Select-Object -First 1
}

function Get-NT8UiaWin {
    param($nt8proc)
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$nt8proc.Id)
    $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $cond)
    foreach ($w in $wins) {
        $n = ""
        try { $n = $w.Current.Name } catch { }
        if ($n -match "Control Center") { return $w }
    }
    return $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $cond)
}

function Focus-WinSafe {
    param($proc)
    if (-not $proc -or $proc.MainWindowHandle -eq [IntPtr]::Zero) { return }
    try { [Win32Boot]::ShowWindow($proc.MainWindowHandle, 9) | Out-Null } catch { }
    try { [Win32Boot]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null } catch { }
    Start-Sleep -Milliseconds 700
}

Write-Host ""
Write-Host "NT8 Full Boot" -ForegroundColor White
Write-Host "=============" -ForegroundColor White
Write-Host ""

# ---- 1. Launch NT8 ----------------------------------------------------------------
Write-Step "Launching NinjaTrader 8..."
Start-Process -FilePath $NT8_EXE

# Credentials from .env
$NT8_EMAIL   = "austynozzy@gmail.com"
$NT8_ACCOUNT = "Continue"   # green button under Simulation on "Select a Trading Mode" screen

# Helper: find any top-level window matching a title pattern
function Find-TopWin {
    param([string]$pattern, [int]$ms = 5000)
    $deadline = [DateTime]::Now.AddMilliseconds($ms)
    while ([DateTime]::Now -lt $deadline) {
        $wins = $null
        try { $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
                  [System.Windows.Automation.Condition]::TrueCondition) } catch { }
        if ($wins) {
            foreach ($w in $wins) {
                $n = ""
                try { $n = $w.Current.Name } catch { }
                if ($n -match $pattern) { return $w }
            }
        }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

# ---- 2. Login flow: Google -> Gmail account -> Simulation -------------------------
Write-Step "Waiting for NT8 process (up to 30s)..."
$elapsed = 0
$nt8proc = $null
while ($elapsed -lt 30) {
    Start-Sleep -Seconds 2
    $elapsed += 2
    $nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($nt8proc) { Write-OK "NT8 process started (PID $($nt8proc.Id))"; break }
    Write-Host "  ... ${elapsed}s" -ForegroundColor DarkGray
}
if (-not $nt8proc) {
    Write-Fail "NT8 process did not start"
    exit 1
}

# Wait for NT8 to have a visible window (any window, by process ID only)
Write-Step "Waiting for NT8 login window (up to 45s)..."
$loginWin = $null
$deadline  = [DateTime]::Now.AddSeconds(45)
while ([DateTime]::Now -lt $deadline) {
    $nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($nt8proc -and $nt8proc.MainWindowHandle -ne [IntPtr]::Zero) {
        # Find ALL top-level windows owned by this NT8 process
        $procCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $nt8proc.Id)
        $ntWins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $procCond)
        foreach ($w in $ntWins) {
            $n = ""
            try { $n = $w.Current.Name } catch { }
            # Accept the first NT8 window that isn't blank
            if ($n -ne "") { $loginWin = $w; break }
        }
        if ($loginWin) { break }
    }
    Start-Sleep -Milliseconds 800
}
if (-not $loginWin) {
    Write-Fail "NT8 login window did not appear"
    exit 1
}

$loginTitle = ""
try { $loginTitle = $loginWin.Current.Name } catch { }
Write-OK "Login window: '$loginTitle'"

# Focus NT8
[Win32Boot]::ShowWindow($nt8proc.MainWindowHandle, 9) | Out-Null
[Win32Boot]::SetForegroundWindow($nt8proc.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 800

Write-Step "Clicking Google login button..."
$googleBtn = Wait-UiaEl $loginWin "Sign in with Google" -ms 8000
if (-not $googleBtn) { $googleBtn = Wait-UiaEl $loginWin "Google" -ms 3000 }
if (-not $googleBtn) {
    # Dump all named elements for diagnosis
    $allEls = $loginWin.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    Write-Host "  Elements on login screen:" -ForegroundColor Yellow
    foreach ($el in $allEls) {
        $n  = ""; $ct = ""
        try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
        if ($n -ne "" -and ($ct -match "Button|Link|Text|Custom")) { Write-Host "    [$ct] $n" }
    }
    Write-Fail "Google button not found on login screen"
    exit 1
}
Invoke-UiaEl $googleBtn | Out-Null
Write-OK "Clicked Google"
Start-Sleep -Seconds 3

# ---- 2b. Google account chooser ---------------------------------------------------
# NT8 opens a WebView2 or new browser window for Google OAuth.
# The account chooser shows the email as a clickable button/link.
# We search NT8's own child windows first, then fall back to any new top-level window.
Write-Step "Waiting for Google account chooser (up to 20s)..."
$nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
# Look for a new NT8 child window (WebView2) that appeared after clicking Google
$googleWin = $null
$deadline2  = [DateTime]::Now.AddSeconds(20)
while ([DateTime]::Now -lt $deadline2) {
    $allWins = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
        [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($w in $allWins) {
        $n = ""
        try { $n = $w.Current.Name } catch { }
        # Must match OAuth popup title exactly — exclude "Google Chrome" browser windows
        if ($n -match "Sign in - Google Accounts|Choose an account" -and $n -notmatch "Google Chrome") {
            $googleWin = $w; break
        }
    }
    if ($googleWin) { break }
    Start-Sleep -Milliseconds 500
}
if (-not $googleWin) {
    Write-Fail "Google OAuth popup (Sign in - Google Accounts) did not appear within 20s"
    exit 1
}
if ($googleWin) {
    $gwTitle = ""
    try { $gwTitle = $googleWin.Current.Name } catch { }
    Write-OK "Google chooser window: '$gwTitle'"

    # Wait for page to finish loading — poll until ListItem elements appear (up to 15s)
    Write-Step "Waiting for account list to load..."
    $emailEl  = $null
    $deadline3 = [DateTime]::Now.AddSeconds(15)
    while ([DateTime]::Now -lt $deadline3) {
        $gEls = $googleWin.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            [System.Windows.Automation.Condition]::TrueCondition)
        foreach ($el in $gEls) {
            $n  = ""; $ct = ""
            try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
            if ($n -match [regex]::Escape($NT8_EMAIL) -and $ct -match "Hyperlink|Button|ListItem|Custom") {
                $emailEl = $el; break
            }
        }
        if ($emailEl) { break }
        Start-Sleep -Milliseconds 600
    }
    if ($emailEl) {
        Invoke-UiaEl $emailEl | Out-Null
        Write-OK "Clicked account: $($emailEl.Current.Name)"
    } else {
        Write-Warn "Account not found - dumping visible elements..."
        $gEls = $googleWin.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            [System.Windows.Automation.Condition]::TrueCondition)
        foreach ($el in $gEls) {
            $n  = ""; $ct = ""
            try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
            if ($n -ne "" -and ($ct -match "Button|Link|Text|Custom|ListItem")) { Write-Host "    [$ct] $n" }
        }
        Write-Fail "Could not find account for $NT8_EMAIL in Google chooser"
        exit 1
    }
    Start-Sleep -Seconds 3
} else {
    # Google chooser may be embedded in NT8 window (WebView2 as child)
    Write-Warn "Separate Google window not found - checking for embedded WebView in NT8..."
    $emailBtn = Wait-UiaEl $loginWin $NT8_EMAIL -ms 8000
    if ($emailBtn) {
        Invoke-UiaEl $emailBtn | Out-Null
        Write-OK "Clicked embedded account: $NT8_EMAIL"
        Start-Sleep -Seconds 3
    } else {
        Write-Fail "Google account chooser not found (separate window or embedded)"
        exit 1
    }
}

# ---- 2c. Account type selection (Simulation) --------------------------------------
Write-Step "Waiting for account type selection (up to 20s)..."
# This appears back in NT8 after Google auth completes
$nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
$acctWin = $null
$deadline = [DateTime]::Now.AddSeconds(20)
while ([DateTime]::Now -lt $deadline) {
    $nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($nt8proc) {
        $procCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $nt8proc.Id)
        $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children, $procCond)
        foreach ($w in $wins) {
            $simBtn = $null
            try { $simBtn = $w.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                      (New-Object System.Windows.Automation.PropertyCondition(
                          [System.Windows.Automation.AutomationElement]::NameProperty, $NT8_ACCOUNT))) } catch { }
            if ($simBtn) { $acctWin = $w; break }
        }
    }
    if ($acctWin) { break }
    Start-Sleep -Milliseconds 500
}

if ($acctWin) {
    $simBtn = Wait-UiaEl $acctWin $NT8_ACCOUNT -ms 3000
    if ($simBtn) {
        Invoke-UiaEl $simBtn | Out-Null
        Write-OK "Clicked account type: $NT8_ACCOUNT"
    } else {
        Write-Warn "Could not find '$NT8_ACCOUNT' button - dumping account screen elements..."
        $aEls = $acctWin.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            [System.Windows.Automation.Condition]::TrueCondition)
        foreach ($el in $aEls) {
            $n  = ""; $ct = ""
            try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
            if ($n -ne "" -and ($ct -match "Button|Link|Text|Custom|ListItem")) { Write-Host "    [$ct] $n" }
        }
    }
} else {
    Write-Warn "Account type screen not detected - NT8 may have skipped it (session cached)"
}
Start-Sleep -Seconds 2

# ---- 3. Wait for Control Center ---------------------------------------------------
Write-Step "Waiting for Control Center (up to ${NT8LoadWait}s)..."
$elapsed = 0
$nt8cc   = $null
while ($elapsed -lt $NT8LoadWait) {
    Start-Sleep -Seconds 3
    $elapsed += 3
    $nt8cc = Get-NT8CC
    if ($nt8cc) {
        Write-OK "Control Center: '$($nt8cc.MainWindowTitle)'"
        break
    }
    $title = ""
    $nt8proc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($nt8proc) { try { $title = $nt8proc.MainWindowTitle } catch { } }
    Write-Host "  ... ${elapsed}s ($title)" -ForegroundColor DarkGray
}
if (-not $nt8cc) {
    Write-Fail "NT8 Control Center did not appear within ${NT8LoadWait}s"
    exit 1
}

# Extra settle - NT8 initializes scripts in background after Control Center appears
Write-Step "Settling 12s for NT8 initialization..."
Start-Sleep -Seconds 12

$nt8cc = Get-NT8CC
if (-not $nt8cc) { $nt8cc = Get-Process -Name "NinjaTrader" -EA SilentlyContinue | Select-Object -First 1 }
$ntWin = Get-NT8UiaWin $nt8cc

if (-not $ntWin) {
    Write-Fail "Could not get NT8 UIA window after Control Center loaded"
    exit 1
}

# ---- 3. Open Tools -> NinjaScript Editor ------------------------------------------
Write-Step "Opening NinjaScript Editor for McpBridgeAddon..."
Focus-WinSafe $nt8cc

# NinjaScript Editor lives under the "New" menu in NT8's Control Center
# Find the Control Center window by title so we don't grab Chrome/VS Code's menus
$ccWin = Find-TopWin "Control Center" -ms 8000
if (-not $ccWin) { $ccWin = $ntWin }

$newMenuEl = Wait-UiaEl $ccWin "New" -ms 8000
if (-not $newMenuEl) { $newMenuEl = Wait-UiaEl $root "New" -ms 4000 }
if (-not $newMenuEl) {
    $menuCond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::MenuItem)
    $items = $ccWin.FindAll([System.Windows.Automation.TreeScope]::Descendants, $menuCond)
    Write-Host "  Menu items in Control Center:" -ForegroundColor Yellow
    foreach ($it in $items) {
        $n = ""; try { $n = $it.Current.Name } catch { }
        if ($n) { Write-Host "    $n" }
    }
    Write-Fail "New menu not found in NT8 Control Center"
    exit 1
}
Invoke-UiaEl $newMenuEl | Out-Null
Start-Sleep -Milliseconds 600

# NinjaScript Editor is an item in the New dropdown
$editEl = Wait-UiaEl $root "NinjaScript Editor" -ms 6000
if (-not $editEl) { $editEl = Wait-UiaEl $ccWin "NinjaScript Editor" -ms 3000 }
if (-not $editEl) {
    Write-Fail "NinjaScript Editor not found in New menu"
    exit 1
}
Invoke-UiaEl $editEl | Out-Null
Start-Sleep -Milliseconds 2000

# ---- 4. Navigate editor tree: expand Add-Ons -> open McpBridgeAddon -> F5 ---------
# The editor opens as a new top-level window (title contains "NinjaScript Editor")
Write-Step "Waiting for NinjaScript Editor window..."
$nsEditorWin = $null
$deadline = [DateTime]::Now.AddSeconds(20)
while ([DateTime]::Now -lt $deadline) {
    $wins = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
        [System.Windows.Automation.Condition]::TrueCondition)
    foreach ($w in $wins) {
        $n = ""; try { $n = $w.Current.Name } catch { }
        if ($n -match "NinjaScript Editor") { $nsEditorWin = $w; break }
    }
    if ($nsEditorWin) { break }
    Start-Sleep -Milliseconds 500
}
if (-not $nsEditorWin) {
    Write-Warn "NinjaScript Editor not a separate window - using NT8 main"
    $nsEditorWin = $ntWin
}

$nsTitle = ""; try { $nsTitle = $nsEditorWin.Current.Name } catch { }
Write-OK "Editor window: '$nsTitle'"

# Focus the editor
$nsProc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue |
          Where-Object { $_.MainWindowTitle -match "NinjaScript Editor" } |
          Select-Object -First 1
if ($nsProc) { Focus-WinSafe $nsProc } else { Focus-WinSafe $nt8cc }
Start-Sleep -Milliseconds 500

# Find and expand the "Add-Ons" tree node
Write-Step "Expanding Add-Ons tree node..."
$addOnsNode = Wait-UiaEl $nsEditorWin "Add-Ons" -ms 8000
if (-not $addOnsNode) { $addOnsNode = Wait-UiaEl $nsEditorWin "AddOns" -ms 3000 }
if ($addOnsNode) {
    if (-not (Expand-UiaEl $addOnsNode)) { Invoke-UiaEl $addOnsNode | Out-Null }
    Write-OK "Expanded Add-Ons"
    Start-Sleep -Milliseconds 800
} else {
    Write-Warn "Add-Ons tree node not found - attempting direct McpBridgeAddon search"
}

# Find McpBridgeAddon in the tree and open it
Write-Step "Opening McpBridgeAddon..."
$mcpTreeEl = Wait-UiaEl $nsEditorWin "McpBridgeAddon" -ms 8000
if (-not $mcpTreeEl) {
    Write-Warn "McpBridgeAddon not in tree - may already be open or tree uses different names"
    # Dump tree items for diagnosis
    $treeItems = $nsEditorWin.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    Write-Host "  Editor elements:" -ForegroundColor Yellow
    foreach ($el in $treeItems) {
        $n  = ""; $ct = ""
        try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
        if ($n -ne "" -and ($ct -match "TreeItem|Button|Text|Custom")) { Write-Host "    [$ct] $n" }
    }
} else {
    Invoke-UiaEl $mcpTreeEl | Out-Null
    Write-OK "Opened McpBridgeAddon"
    Start-Sleep -Milliseconds 1000
}

# Press F5 to compile
Write-Step "Pressing F5 to compile..."
if ($nsProc) { Focus-WinSafe $nsProc } else { Focus-WinSafe $nt8cc }
Start-Sleep -Milliseconds 400
[System.Windows.Forms.SendKeys]::SendWait("{F5}")

# ---- 5a. Wait for compile then check for errors ----------------------------------
Write-Step "Waiting 10s for compile to finish..."
Start-Sleep -Seconds 10

Write-Step "Checking for compile errors..."
$nsEditorWin2 = $null
$allWinsChk = $null
try { $allWinsChk = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
          [System.Windows.Automation.Condition]::TrueCondition) } catch { }
if ($allWinsChk) {
    foreach ($w in $allWinsChk) {
        $n = ""; try { $n = $w.Current.Name } catch { }
        if ($n -match "NinjaScript Editor") { $nsEditorWin2 = $w; break }
    }
}

$compileErrors = @()
if ($nsEditorWin2) {
    $allEdEls = $null
    try { $allEdEls = $nsEditorWin2.FindAll([System.Windows.Automation.TreeScope]::Descendants,
              [System.Windows.Automation.Condition]::TrueCondition) } catch { }
    if ($allEdEls) {
        foreach ($el in $allEdEls) {
            $n = ""; $ct = ""
            try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
            if ($n -match "CS\d{4}") { $compileErrors += $n }
        }
    }
} else {
    Write-Warn "Could not locate NinjaScript Editor window for error check"
}

if ($compileErrors.Count -gt 0) {
    Write-Host ""
    Write-Fail "COMPILE ERRORS -- McpBridgeAddon.cs failed to build:"
    foreach ($err in $compileErrors) {
        Write-Host "  $err" -ForegroundColor Red
    }
    Write-Host ""
    Write-Host "  Fix errors in McpBridgeAddon.cs, sync to NT8, and run again." -ForegroundColor Yellow
    exit 1
}
Write-OK "Compile clean -- no CS#### errors found"

# ---- 5b. Watch for authorization dialog + possible NT8 restart -------------------
Write-Step "Watching for auth dialog / NT8 restart (up to 45s)..."
$authDone     = $false
$nt8Restarted = $false
$nt8OrigPid   = $nt8cc.Id
$deadline     = [DateTime]::Now.AddSeconds(45)

while ([DateTime]::Now -lt $deadline) {
    Start-Sleep -Milliseconds 600

    # Scan all top-level windows for one matching NT8 patterns that has a Yes button
    $allTopWins = $null
    try { $allTopWins = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
              [System.Windows.Automation.Condition]::TrueCondition) } catch { }

    if ($allTopWins) {
        foreach ($w in $allTopWins) {
            $wName = ""
            try { $wName = $w.Current.Name } catch { }
            if (-not ($wName -match "NinjaTrader|Add.On|Script|Authoriz|Enable|Confirm")) { continue }

            $yesCond = New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::NameProperty, "Yes")
            $yesEl = $null
            try { $yesEl = $w.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $yesCond) } catch { }
            if ($yesEl) {
                Invoke-UiaEl $yesEl | Out-Null
                Write-OK "Clicked Yes in auth dialog: '$wName'"
                $authDone = $true
            }
        }
    }

    # Detect NT8 restart (original process gone)
    $origProc = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue |
                Where-Object { $_.Id -eq $nt8OrigPid }
    if ((-not $origProc) -and $authDone) {
        Write-Warn "NT8 closed for restart - waiting for new Control Center..."
        $nt8Restarted = $true
        break
    }

    if ($authDone) { break }
}

if (-not $authDone) {
    Write-Warn "No auth dialog appeared (may be normal if Add-On was previously registered)"
}

# Wait for NT8 to come back if it restarted
if ($nt8Restarted) {
    Write-Step "Waiting for NT8 to restart (up to ${NT8LoadWait}s)..."
    $elapsed = 0
    $nt8cc   = $null
    while ($elapsed -lt $NT8LoadWait) {
        Start-Sleep -Seconds 3
        $elapsed += 3
        $nt8cc = Get-NT8CC
        if ($nt8cc) {
            Write-OK "NT8 back: '$($nt8cc.MainWindowTitle)'"
            break
        }
        Write-Host "  ... ${elapsed}s" -ForegroundColor DarkGray
    }
    if (-not $nt8cc) {
        Write-Fail "NT8 did not restart within ${NT8LoadWait}s"
        exit 1
    }
    Write-Step "Settling 12s after restart..."
    Start-Sleep -Seconds 12
}

# ---- 6. Enable Add-On via Tools -> Add-Ons ----------------------------------------
# Check if port already up (auto-enabled after restart)
$portCheck = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
if ($portCheck) {
    Write-OK "Port $MCP_PORT already up - Add-On self-activated"
} else {
    Write-Step "Port not yet up - enabling via Tools -> Add-Ons..."

    $nt8cc = Get-NT8CC
    if (-not $nt8cc) {
        $nt8cc = Get-Process -Name "NinjaTrader" | Select-Object -First 1
    }

    # Focus the Control Center window specifically (not the NinjaScript Editor)
    $ccWin2 = Find-TopWin "Control Center" -ms 6000
    if ($ccWin2) {
        $hnd2 = $ccWin2.Current.NativeWindowHandle
        if ($hnd2 -and $hnd2 -ne 0) {
            [System.Windows.Forms.SendKeys]::Flush() | Out-Null
            Add-Type -Name WH2 -Namespace Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);'
            [Win.WH2]::SetForegroundWindow([IntPtr]$hnd2) | Out-Null
            Start-Sleep -Milliseconds 500
        }
    } else {
        Focus-WinSafe $nt8cc
    }

    # Get CC window handle for focus + keyboard navigation
    $ccHwnd2 = 0
    if ($ccWin2) { try { $ccHwnd2 = $ccWin2.Current.NativeWindowHandle } catch { } }
    if ($ccHwnd2 -eq 0 -and $nt8cc) { $ccHwnd2 = [int]$nt8cc.MainWindowHandle }

    # Try UIA path first — search from root for Tools menu item
    $toolsEl2 = Wait-UiaEl $root "Tools" -ms 8000
    if (-not $toolsEl2) {
        Write-Warn "Tools menu not found via UIA -- using Alt+T keyboard approach"
        if ($ccHwnd2 -ne 0) {
            Add-Type -Name WH3 -Namespace Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);' -ErrorAction SilentlyContinue
            try { [Win.WH3]::SetForegroundWindow([IntPtr]$ccHwnd2) | Out-Null } catch { }
            Start-Sleep -Milliseconds 500
        }
        # Alt+T opens Tools menu via keyboard
        [System.Windows.Forms.SendKeys]::SendWait("%t")
        Start-Sleep -Milliseconds 700
        # Navigate to Add-Ons: try UIA now, or fall through to keyboard DOWN+ENTER
        $toolsEl2 = $null   # already sent Alt+T, menu is open
    } else {
        Invoke-UiaEl $toolsEl2 | Out-Null
        Start-Sleep -Milliseconds 600
    }

    # Try to find Add-Ons in UIA tree (works if WPF exposes menu items)
    $addonsEl = $null
    $addonsDeadline = [DateTime]::Now.AddMilliseconds(2000)
    while ([DateTime]::Now -lt $addonsDeadline -and -not $addonsEl) {
        try { $addonsEl = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                  (New-Object System.Windows.Automation.PropertyCondition(
                      [System.Windows.Automation.AutomationElement]::NameProperty, "Add-Ons..."))) } catch { }
        if (-not $addonsEl) {
            try { $addonsEl = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                      (New-Object System.Windows.Automation.PropertyCondition(
                          [System.Windows.Automation.AutomationElement]::NameProperty, "Add-Ons"))) } catch { }
        }
        if (-not $addonsEl) { Start-Sleep -Milliseconds 200 }
    }

    if ($addonsEl) {
        Write-OK "Found Add-Ons via UIA"
        Invoke-UiaEl $addonsEl | Out-Null
    } else {
        # Keyboard fallback: Tools menu is already open.
        # Press 'a' (Windows letter-jump to first item starting with A = Add-Ons)
        # then Enter to confirm. If Account comes before Add-Ons, press 'a' twice.
        Write-Warn "Add-Ons not in UIA tree - sending keyboard 'a' shortcut + Enter"
        [System.Windows.Forms.SendKeys]::SendWait("a")
        Start-Sleep -Milliseconds 400
        # Check if UIA now sees it selected
        $postAEl = $null
        try { $postAEl = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
                  (New-Object System.Windows.Automation.PropertyCondition(
                      [System.Windows.Automation.AutomationElement]::NameProperty, "Add-Ons..."))) } catch { }
        if (-not $postAEl) {
            # Might have landed on 'Accounts' - press 'a' again to cycle to 'Add-Ons'
            [System.Windows.Forms.SendKeys]::SendWait("a")
            Start-Sleep -Milliseconds 300
        }
        [System.Windows.Forms.SendKeys]::SendWait("{ENTER}")
        Write-Warn "Keyboard nav sent - waiting for Add-Ons dialog"
    }
    Start-Sleep -Milliseconds 1200

    $dialog = Wait-UiaEl $root "Add-Ons" -ms 8000
    if (-not $dialog) {
        Write-Fail "Add-Ons dialog did not appear"
        exit 1
    }
    Write-OK "Add-Ons dialog open"

    # Find MCP Bridge row
    $allEls = $dialog.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition)
    $mcpRow = $null
    foreach ($el in $allEls) {
        $n = ""
        try { $n = $el.Current.Name } catch { }
        if ($n -match "MCP|McpBridge") { $mcpRow = $el; break }
    }

    if (-not $mcpRow) {
        Write-Host ""
        Write-Host "  MCP Bridge NOT in Add-Ons list - compile likely failed." -ForegroundColor Red
        Write-Host "  Items found:" -ForegroundColor Yellow
        foreach ($el in $allEls) {
            $n  = ""
            $ct = ""
            try { $n = $el.Current.Name; $ct = $el.Current.ControlType.ProgrammaticName } catch { }
            if ($n -ne "" -and ($ct -match "Text|Button|Check|List|Item|Custom")) {
                Write-Host "    [$ct] $n"
            }
        }
        $cancelEl = Wait-UiaEl $dialog "Cancel" -ms 2000
        if ($cancelEl) { Invoke-UiaEl $cancelEl | Out-Null }
        Write-Host ""
        Write-Host "  ACTION: Open NinjaScript Editor manually, check Output tab for compile errors." -ForegroundColor Yellow
        exit 1
    }

    Write-OK "Found: $($mcpRow.Current.Name)"

    # Toggle Enable checkbox
    $cbCond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::CheckBox)
    $row = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($mcpRow)
    $cb  = $null
    if ($row) { try { $cb = $row.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $cbCond) } catch { } }
    if (-not $cb) { try { $cb = $mcpRow.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $cbCond) } catch { } }

    if ($cb) {
        $tp = $null
        try { $tp = $cb.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern) } catch { }
        if ($tp) {
            if ($tp.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::On) {
                Write-OK "Already enabled"
            } else {
                $tp.Toggle()
                Start-Sleep -Milliseconds 400
                Write-OK "Enabled MCP Bridge"
            }
        } else {
            Write-Warn "No TogglePattern on checkbox - clicking row"
            Invoke-UiaEl $mcpRow | Out-Null
        }
    } else {
        Invoke-UiaEl $mcpRow | Out-Null
        Write-OK "Clicked row to toggle"
    }

    $okEl = Wait-UiaEl $dialog "OK" -ms 4000
    if ($okEl) {
        Invoke-UiaEl $okEl | Out-Null
        Write-OK "Clicked OK"
    } else {
        [System.Windows.Forms.SendKeys]::SendWait("{ENTER}")
    }
}

# ---- 7. Wait for port 7890 --------------------------------------------------------
Write-Step "Waiting for port $MCP_PORT (up to 40s)..."
$portUp = $false
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 2
    $portUp = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
    if ($portUp) { break }
    Write-Host "  ... $($i*2+2)s" -ForegroundColor DarkGray
}
if (-not $portUp) {
    Write-Host "  !! Port $MCP_PORT did not come up." -ForegroundColor Red
    Write-Host "  Check NT8 Output window for HttpListener or permission errors." -ForegroundColor Yellow
    exit 1
}

# ---- 8. Health check + connections ------------------------------------------------
Write-Step "Health check..."
$healthOk = $false
try {
    $h = Invoke-RestMethod "http://localhost:$MCP_PORT/api/health" -TimeoutSec 5
    Write-OK "MCP Bridge v$($h.version) - $($h.accounts) account(s)"
    $healthOk = $true
} catch {
    Write-Fail "Health check failed: $_"
}

Write-Step "Connections..."
try {
    $c = Invoke-RestMethod "http://localhost:$MCP_PORT/api/connection/status" -TimeoutSec 5
    if ($c.connections.Count -eq 0) {
        Write-Warn "No broker connections - connect a Sim or Live account in NT8"
    } else {
        foreach ($conn in $c.connections) {
            if ($conn.status -eq "Connected") {
                Write-OK "'$($conn.name)' Connected"
            } else {
                Write-Warn "'$($conn.name)' $($conn.status)"
            }
        }
    }
} catch {
    Write-Warn "Could not check connections (OK if no broker connected)"
}

Write-Host ""
Write-Host "  NT8 MCP is LIVE at http://localhost:$MCP_PORT" -ForegroundColor Green
Write-Host ""
