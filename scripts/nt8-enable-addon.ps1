# nt8-enable-addon.ps1 -- Enable the MCP Bridge Add-On in a running NT8 instance
#
# Requires NT8 to be running and McpBridgeAddon to be compiled.
# Uses Windows UI Automation to open Tools -> Add-Ons, tick Enable, click OK.
# Run this once after first compile, or any time the Add-On gets disabled.

param([int]$TimeoutMs = 8000)

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

Add-Type @"
using System;
using System.Runtime.InteropServices;
public class Win32Helper2 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
}
"@

function Write-Step { param([string]$m) Write-Host "  $m" -ForegroundColor Cyan }
function Write-OK   { param([string]$m) Write-Host "  [OK] $m" -ForegroundColor Green }
function Write-Fail { param([string]$m) Write-Host "  [!!] $m" -ForegroundColor Red }
function Write-Warn { param([string]$m) Write-Host "  [>>] $m" -ForegroundColor Yellow }

$nt8 = Get-Process -Name "NinjaTrader" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $nt8) { Write-Fail "NinjaTrader is not running"; exit 1 }

Write-Step "Focusing NT8 (PID $($nt8.Id))..."
[Win32Helper2]::ShowWindow($nt8.MainWindowHandle, 9) | Out-Null
[Win32Helper2]::SetForegroundWindow($nt8.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 700

$root = [System.Windows.Automation.AutomationElement]::RootElement

function Wait-UiaElement {
    param($parent, $name, $ms = 6000)
    $cond = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::NameProperty, $name)
    $deadline = [DateTime]::Now.AddMilliseconds($ms)
    while ([DateTime]::Now -lt $deadline) {
        $el = $parent.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if ($el) { return $el }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Click-Uia {
    param($el)
    if (-not $el) { return $false }
    $p = $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    if ($p) { $p.Invoke(); return $true }
    # Fallback: simulate mouse click at center of element
    $rect = $el.Current.BoundingRectangle
    $cx = [int]($rect.Left + $rect.Width / 2)
    $cy = [int]($rect.Top + $rect.Height / 2)
    [System.Windows.Forms.Cursor]::Position = New-Object System.Drawing.Point($cx, $cy)
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.SendKeys]::SendWait(" ")
    return $true
}

# Find NT8 window
$procCond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $nt8.Id)
$nt8Win = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $procCond)
if (-not $nt8Win) { Write-Fail "Could not find NT8 UIA window"; exit 1 }

# Open Tools menu
Write-Step "Opening Tools menu..."
$toolsEl = Wait-UiaElement $nt8Win "Tools" -ms 5000
if (-not $toolsEl) {
    Write-Fail "Could not find Tools menu in NT8 window"
    Write-Warn "Make sure NT8 Control Center is the active window and not minimized"
    exit 1
}
Click-Uia $toolsEl | Out-Null
Start-Sleep -Milliseconds 500

# Click Add-Ons
Write-Step "Clicking Add-Ons..."
$addonsEl = Wait-UiaElement $nt8Win "Add-Ons..." -ms 3000
if (-not $addonsEl) { $addonsEl = Wait-UiaElement $nt8Win "Add-Ons" -ms 2000 }
if (-not $addonsEl) {
    Write-Fail "Add-Ons menu item not found"
    [System.Windows.Forms.SendKeys]::SendWait("{ESC}")
    exit 1
}
Click-Uia $addonsEl | Out-Null
Start-Sleep -Milliseconds 800

# Wait for Add-Ons dialog
Write-Step "Waiting for Add-Ons dialog..."
$dialog = Wait-UiaElement $root "Add-Ons" -ms 6000
if (-not $dialog) {
    Write-Fail "Add-Ons dialog did not appear"
    exit 1
}
Write-OK "Add-Ons dialog open"

# Find MCP Bridge
$allEls = $dialog.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
$mcpEl = $null
foreach ($el in $allEls) {
    $n = $el.Current.Name
    if ($n -match "MCP|McpBridge|MCP Bridge") { $mcpEl = $el; break }
}

if (-not $mcpEl) {
    Write-Fail "MCP Bridge not found in Add-Ons dialog"
    Write-Warn "This means McpBridgeAddon.cs has not been compiled yet."
    Write-Warn "NT8 may still be compiling -- wait 30s and try again."
    Write-Warn "Or open: Tools -> Edit NinjaScript -> Add-On -> F5 to force compile."
    # List what IS there so user can see
    Write-Host ""
    Write-Host "  Add-Ons found in dialog:" -ForegroundColor Yellow
    foreach ($el in $allEls) {
        $n = $el.Current.Name
        $ct = $el.Current.ControlType.ProgrammaticName
        if ($n -ne "" -and $ct -match "Text|Button|CheckBox|ListItem") {
            Write-Host "    [$ct] $n"
        }
    }
    $cancelEl = Wait-UiaElement $dialog "Cancel" -ms 2000
    if ($cancelEl) { Click-Uia $cancelEl | Out-Null }
    exit 1
}

Write-OK "Found: $($mcpEl.Current.Name)"

# Find and toggle the Enable checkbox -- check the parent row for a checkbox
$checkBoxCond = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
    [System.Windows.Automation.ControlType]::CheckBox)
$row = [System.Windows.Automation.TreeWalker]::RawViewWalker.GetParent($mcpEl)
$cb = $null
if ($row) { $cb = $row.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $checkBoxCond) }
if (-not $cb) { $cb = $mcpEl.FindFirst([System.Windows.Automation.TreeScope]::Subtree, $checkBoxCond) }

if ($cb) {
    $tp = $cb.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
    if ($tp) {
        $state = $tp.Current.ToggleState
        if ($state -eq [System.Windows.Automation.ToggleState]::On) {
            Write-OK "MCP Bridge is already enabled"
        } else {
            $tp.Toggle()
            Start-Sleep -Milliseconds 300
            Write-OK "Enabled MCP Bridge"
        }
    }
} else {
    # No discrete checkbox found -- click the row to toggle
    Write-Warn "Checkbox not found separately -- clicking row to toggle"
    Click-Uia $mcpEl | Out-Null
    Start-Sleep -Milliseconds 300
}

# Click OK
$okEl = Wait-UiaElement $dialog "OK" -ms 3000
if ($okEl) {
    Click-Uia $okEl | Out-Null
    Write-OK "Clicked OK -- MCP Bridge activating"
} else {
    Write-Warn "OK button not found -- pressing Enter"
    [System.Windows.Forms.SendKeys]::SendWait("{ENTER}")
}

# Wait for port
Write-Step "Waiting for port $([int]7890)..."
$MCP_PORT = 7890
$portUp   = $false
for ($i = 0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 2
    $portUp = (Test-NetConnection -ComputerName localhost -Port $MCP_PORT -WarningAction SilentlyContinue).TcpTestSucceeded
    if ($portUp) { break }
    Write-Host "  ... $($i*2+2) s" -ForegroundColor DarkGray
}

if ($portUp) {
    $h = Invoke-RestMethod "http://localhost:$MCP_PORT/api/health" -TimeoutSec 5
    Write-OK "MCP Bridge v$($h.version) is LIVE"
} else {
    Write-Fail "Port $MCP_PORT still not up -- check NT8 Output window for compile errors"
    exit 1
}
