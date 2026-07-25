# nt8-mcp-start.ps1 -- Full NT8 MCP automation
#
# Automatically:
#   1. Ensures Node deps are installed
#   2. Closes NT8 (forces recompile of McpBridgeAddon.cs on next start)
#   3. Launches NT8, waits for Control Center (not just the splash/welcome)
#   4. Uses Windows UI Automation to enable the MCP Bridge Add-On
#   5. Verifies port 7890, health, connections, accounts
#
# Usage:
#   .\nt8-mcp-start.ps1              -- full run
#   .\nt8-mcp-start.ps1 -SkipRestart -- skip NT8 restart (already compiled + running)
#   .\nt8-mcp-start.ps1 -CheckOnly   -- status check only

param(
    [switch]$SkipRestart,
    [switch]$CheckOnly,
    [int]$NT8LoadWait = 90    # seconds to wait for NT8 Control Center
)

$NT8_EXE    = "C:\Program Files\NinjaTrader 8\bin\NinjaTrader.exe"
$MCP_PORT   = 7890
$MCP_DIR    = Split-Path $PSScriptRoot -Parent
$NT8_DOCS   = "C:\Users\austy\OneDrive\Documents\NinjaTrader 8"
$CUSTOM_DLL = "$NT8_DOCS\bin\Custom\NinjaTrader.Custom.dll"
$ADDON_CS   = "$NT8_DOCS\bin\Custom\AddOns\McpBridgeAddon.cs"

function Write-Step { param([string]$m) Write-Host "  $m" -ForegroundColor Cyan }
function Write-OK   { param([string]$m) Write-Host "  [OK] $m" -ForegroundColor Green }
function Write-Fail { param([string]$m) Write-Host "  [!!] $m" -ForegroundColor Red }
function Write-Warn { param([string]$m) Write-Host "  [>>] $m" -ForegroundColor Yellow }

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32Helper {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@

Write-Host ""
Write-Host "NT8 MCP Startup" -ForegroundColor White
Write-Host "===============" -ForegroundColor White
Write-Host ""

# ---- 1. Node deps --------------------------------------------------------------
Write-Step "Node.js dependencies..."
if (-not (Test-Path "$MCP_DIR\node_modules\axios")) {
    Write-Warn "Installing npm packages..."
    Push-Location $MCP_DIR; npm install 2>&1 | Out-Null; Pop-Location
}
if (Test-Path "$MCP_DIR\node_modules\axios") { Write-OK "Dependencies ready" }
else { Write-Fail "npm install failed"; exit 1 }

# ---- CheckOnly ----------------------------------------------------------------
if ($CheckOnly) {
    $portUp = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
    if ($portUp) {
        $h = Invoke-RestMethod "http://localhost:$MCP_PORT/api/health" -TimeoutSec 5
        Write-OK "MCP Bridge v$($h.version) UP -- $($h.accounts) account(s)"
        exit 0
    } else {
        Write-Fail "Port $MCP_PORT not responding"
        exit 1
    }
}

# ---- SkipRestart -- just run the enable step if needed -----------------------
if ($SkipRestart) {
    $portUp = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
    if ($portUp) {
        $h = Invoke-RestMethod "http://localhost:$MCP_PORT/api/health" -TimeoutSec 5
        Write-OK "Port $MCP_PORT already up (v$($h.version)) -- skipping restart"
        # Jump to final checks
        $skipToChecks = $true
    } else {
        $skipToChecks = $false
        Write-Warn "Port not up -- will attempt to enable Add-On in running NT8"
    }
} else {
    $skipToChecks = $false
}

if (-not $skipToChecks) {

    # ---- 2. Check compilation state -------------------------------------------
    if (-not $SkipRestart) {
        Write-Step "Checking compilation state..."
        if (Test-Path $ADDON_CS) {
            $csTime  = (Get-Item $ADDON_CS).LastWriteTime
            $dllTime = if (Test-Path $CUSTOM_DLL) { (Get-Item $CUSTOM_DLL).LastWriteTime } else { [DateTime]::MinValue }
            if ($csTime -gt $dllTime) {
                Write-Warn "McpBridgeAddon.cs ($csTime) newer than DLL ($dllTime) -- will recompile on restart"
            } else {
                Write-OK "Add-On already compiled (DLL: $dllTime)"
            }
        } else {
            Write-Fail "McpBridgeAddon.cs not found at $ADDON_CS -- copy it first"
            exit 1
        }

        # ---- 3. Stop NT8 -------------------------------------------------------
        $nt8 = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue
        if ($nt8) {
            Write-Step "Stopping NinjaTrader..."
            $nt8.CloseMainWindow() | Out-Null
            if (-not $nt8.WaitForExit(12000)) {
                Write-Warn "Graceful close timed out -- forcing..."
                Stop-Process -Name "NinjaTrader" -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 2
            }
            Write-OK "NinjaTrader stopped"
        } else {
            Write-OK "NinjaTrader was not running"
        }

        # ---- 4. Start NT8 ------------------------------------------------------
        Write-Step "Launching NinjaTrader 8..."
        Start-Process -FilePath $NT8_EXE
    }

    # ---- 5. Wait for Control Center (not just the splash/welcome) -------------
    Write-Step "Waiting for NT8 Control Center (up to $NT8LoadWait s)..."
    $elapsed   = 0
    $nt8Win    = $null
    $foundCC   = $false

    while ($elapsed -lt $NT8LoadWait) {
        Start-Sleep -Seconds 3
        $elapsed += 3

        $nt8 = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue
        if (-not $nt8) { Write-Host "  ... $elapsed s (waiting for process)" -ForegroundColor DarkGray; continue }

        # Check for the Control Center window by title -- title contains "Control Center"
        $allNtWins = Get-Process -Name "NinjaTrader" |
            Where-Object { $_.MainWindowTitle -match "Control Center" }

        if ($allNtWins) {
            $foundCC = $true
            Write-OK "Control Center found: '$($allNtWins[0].MainWindowTitle)'"
            break
        }

        Write-Host "  ... $elapsed s ($($nt8.MainWindowTitle))" -ForegroundColor DarkGray
    }

    if (-not $foundCC) {
        Write-Fail "NT8 Control Center did not appear within $NT8LoadWait seconds"
        Write-Warn "NT8 may be showing a connection/welcome dialog. Re-run with -SkipRestart after dismissing it."
        exit 1
    }

    # Extra settle -- menus take a moment to be interactive after window appears
    Write-Step "Waiting for NT8 menus to become ready..."
    Start-Sleep -Seconds 5

    $nt8 = Get-Process -Name "NinjaTrader" | Where-Object { $_.MainWindowTitle -match "Control Center" } | Select-Object -First 1

    # ---- 6. Enable Add-On via UI Automation -----------------------------------
    Write-Step "Enabling MCP Bridge via UI Automation..."

    function Wait-UiaEl {
        param($parent, $name, $ms = 8000)
        $cond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::NameProperty, $name)
        $deadline = [DateTime]::Now.AddMilliseconds($ms)
        while ([DateTime]::Now -lt $deadline) {
            $el = $parent.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
            if ($el) { return $el }
            Start-Sleep -Milliseconds 300
        }
        return $null
    }

    function Click-UiaEl {
        param($el)
        if (-not $el) { return $false }
        $p = $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
        if ($p) { $p.Invoke(); return $true }
        return $false
    }

    $uiaOk = $false
    try {
        [Win32Helper]::ShowWindow($nt8.MainWindowHandle, 9) | Out-Null
        [Win32Helper]::SetForegroundWindow($nt8.MainWindowHandle) | Out-Null
        Start-Sleep -Milliseconds 800

        $root = [System.Windows.Automation.AutomationElement]::RootElement
        $procCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $nt8.Id)
        $ntUiaWin = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $procCond)

        if (-not $ntUiaWin) { throw "NT8 UIA window not found" }

        # Open Tools menu
        $toolsEl = Wait-UiaEl $ntUiaWin "Tools" -ms 6000
        if (-not $toolsEl) {
            # NT8 uses the menu bar -- try finding it as a menu item
            $menuCond = New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
                [System.Windows.Automation.ControlType]::MenuItem)
            $allMenus = $ntUiaWin.FindAll([System.Windows.Automation.TreeScope]::Descendants, $menuCond)
            Write-Warn "Menu items found: $(($allMenus | ForEach-Object { $_.Current.Name }) -join ', ')"
            throw "Tools menu not found"
        }

        Click-UiaEl $toolsEl | Out-Null
        Start-Sleep -Milliseconds 600

        # Open Add-Ons
        $addonsEl = Wait-UiaEl $ntUiaWin "Add-Ons..." -ms 4000
        if (-not $addonsEl) { $addonsEl = Wait-UiaEl $ntUiaWin "Add-Ons" -ms 2000 }
        if (-not $addonsEl) { throw "Add-Ons menu item not found" }

        Click-UiaEl $addonsEl | Out-Null
        Start-Sleep -Milliseconds 1000

        # Wait for Add-Ons dialog
        $dialog = Wait-UiaEl $root "Add-Ons" -ms 8000
        if (-not $dialog) { throw "Add-Ons dialog did not appear" }
        Write-OK "Add-Ons dialog open"

        # Find MCP Bridge row
        $allEls = $dialog.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            [System.Windows.Automation.Condition]::TrueCondition)
        $mcpEl = $null
        foreach ($el in $allEls) {
            if ($el.Current.Name -match "MCP|McpBridge|MCP Bridge") { $mcpEl = $el; break }
        }

        if (-not $mcpEl) {
            Write-Warn "MCP Bridge not in Add-Ons list. Items visible:"
            foreach ($el in $allEls) {
                $n  = $el.Current.Name
                $ct = $el.Current.ControlType.ProgrammaticName
                if ($n -ne "" -and $ct -match "Text|Button|Check|List|Item|Custom") {
                    Write-Host "    [$ct] $n" -ForegroundColor DarkGray
                }
            }
            $cancelEl = Wait-UiaEl $dialog "Cancel" -ms 2000
            if ($cancelEl) { Click-UiaEl $cancelEl | Out-Null }
            throw "MCP Bridge not found in Add-Ons dialog -- compile may not have completed"
        }

        Write-OK "Found MCP Bridge in Add-Ons list"

        # Toggle the Enable checkbox
        $cbCond = New-Object System.Windows.Automation.PropertyCondition(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::CheckBox)
        $row = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($mcpEl)
        $cb  = $null
        if ($row) { $cb = $row.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $cbCond) }
        if (-not $cb) { $cb = $mcpEl.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $cbCond) }

        if ($cb) {
            $tp = $cb.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
            if ($tp) {
                if ($tp.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::On) {
                    Write-OK "Already enabled"
                } else {
                    $tp.Toggle()
                    Start-Sleep -Milliseconds 400
                    Write-OK "Enabled MCP Bridge"
                }
            }
        } else {
            # Click row directly to toggle
            Click-UiaEl $mcpEl | Out-Null
            Write-OK "Clicked MCP Bridge row to enable"
        }

        # Click OK
        $okEl = Wait-UiaEl $dialog "OK" -ms 4000
        if ($okEl) { Click-UiaEl $okEl | Out-Null; Write-OK "Clicked OK" }
        else { [System.Windows.Forms.SendKeys]::SendWait("{ENTER}") }

        $uiaOk = $true

    } catch {
        Write-Warn "UI Automation error: $_"
        Write-Warn "Trying SendKeys fallback (Alt+T for Tools menu)..."
        $nt8Running = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle -match "Control Center" }
        if ($nt8Running) {
            [Win32Helper]::SetForegroundWindow($nt8Running[0].MainWindowHandle) | Out-Null
            Start-Sleep -Milliseconds 500
            [System.Windows.Forms.SendKeys]::SendWait("%t")
            Start-Sleep -Milliseconds 500
            [System.Windows.Forms.SendKeys]::SendWait("{DOWN}{DOWN}{DOWN}{DOWN}{DOWN}{DOWN}{ENTER}")
            Write-Warn "SendKeys sent. If Add-Ons dialog opened, tick MCP Bridge and click OK, then re-run with -SkipRestart"
        }
    }

    # ---- 7. Wait for port 7890 ------------------------------------------------
    Write-Step "Waiting for port $MCP_PORT to come up..."
    $portUp  = $false
    for ($i = 0; $i -lt 15; $i++) {
        Start-Sleep -Seconds 2
        $portUp = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
        if ($portUp) { break }
        Write-Host "  ... $($i*2+2) s" -ForegroundColor DarkGray
    }

    if (-not $portUp) {
        Write-Fail "Port $MCP_PORT did not come up"
        if (-not $uiaOk) {
            Write-Host ""
            Write-Host "  Action required in NT8:" -ForegroundColor Yellow
            Write-Host "    Tools -> Add-Ons -> tick 'MCP Bridge' -> OK"
            Write-Host "  Then re-run: .\nt8-mcp-start.ps1 -SkipRestart"
        } else {
            Write-Warn "Add-On was enabled but bridge did not start -- check NT8 Output window"
        }
        exit 1
    }

} # end if (-not $skipToChecks)

# ---- Final checks -------------------------------------------------------------
Write-Step "Health check..."
try {
    $h = Invoke-RestMethod "http://localhost:$MCP_PORT/api/health" -TimeoutSec 5
    Write-OK "MCP Bridge v$($h.version) -- $($h.accounts) account(s)"
} catch { Write-Fail "Health check failed: $_"; exit 1 }

Write-Step "Broker connections..."
try {
    $c = Invoke-RestMethod "http://localhost:$MCP_PORT/api/connection/status" -TimeoutSec 5
    if ($c.connections.Count -eq 0) {
        Write-Warn "No connections -- connect a Sim or Live account in NT8"
    } else {
        foreach ($conn in $c.connections) {
            if ($conn.status -eq "Connected") { Write-OK "'$($conn.name)' Connected" }
            else                              { Write-Warn "'$($conn.name)' $($conn.status)" }
        }
    }
} catch { Write-Warn "Could not check connections" }

Write-Step "Accounts..."
try {
    $accounts = Invoke-RestMethod "http://localhost:$MCP_PORT/api/accounts" -TimeoutSec 5
    if ($accounts -and $accounts.Count -gt 0) {
        foreach ($a in $accounts) { Write-OK "'$($a.name)' Net Liq: $($a.netLiquidation)" }
    } else {
        Write-Warn "No accounts visible yet -- connect a broker/sim in NT8"
    }
} catch { Write-Warn "Could not check accounts" }

Write-Host ""
Write-Host "  NT8 MCP is UP and ready." -ForegroundColor Green
Write-Host "  Endpoint: http://localhost:$MCP_PORT/api/health" -ForegroundColor DarkGray
Write-Host ""
