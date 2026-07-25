# McpBridgeAddon -- Install Guide

The Add-On runs **inside** NinjaTrader 8 and exposes its internals over HTTP on `localhost:7890`.
The Node.js MCP server connects to this port. Without it, every tool fails.

---

## Step 1 -- Copy the source file

Copy `McpBridgeAddon.cs` to NT8's custom Add-Ons folder:

```
%USERPROFILE%\Documents\NinjaTrader 8\bin\Custom\AddOns\McpBridgeAddon.cs
```

PowerShell:
```powershell
Copy-Item "nt8-addon\McpBridgeAddon.cs" `
    "$env:USERPROFILE\Documents\NinjaTrader 8\bin\Custom\AddOns\McpBridgeAddon.cs" -Force
```

If your Documents folder is in OneDrive, adjust the path:
```powershell
Copy-Item "nt8-addon\McpBridgeAddon.cs" `
    "$env:USERPROFILE\OneDrive\Documents\NinjaTrader 8\bin\Custom\AddOns\McpBridgeAddon.cs" -Force
```

---

## Step 2 -- Compile inside NT8

> **NinjaScript Editor is under New, not Tools.**

1. Open NinjaTrader 8 (log in, reach Control Center)
2. Click **New -> NinjaScript Editor** in the Control Center menu bar
3. In the left file tree, expand **Add-Ons**
4. Click **McpBridgeAddon** to open the file
5. Press **F5** to compile

If the compile succeeds with no errors, continue to Step 3.

If a dialog appears saying NT8 detected new add-on(s), click **Yes**.
NT8 will close and reopen. After restart, go straight to Step 4.

---

## Step 3 -- Enable the Add-On

If NT8 did not automatically enable the Add-On after the restart:

1. In NT8 Control Center: **Tools -> Add-Ons**
2. Find **McpBridgeAddon** in the list
3. Check the **Enable** checkbox
4. Click **OK**

NT8 logs: `MCP Bridge listening on port 7890`

---

## Step 4 -- Verify

```powershell
curl.exe http://localhost:7890/api/health
# Expected: {"status":"ok","version":"1.2.0","port":7890,"accounts":N}

Test-NetConnection -ComputerName localhost -Port 7890
# TcpTestSucceeded : True
```

---

## Step 5 -- Register with Claude Code

Add to `~/.claude/settings.json` under `mcpServers`:

```json
"ninjatrader": {
  "command": "node",
  "args": ["C:/path/to/ninjatrader-mcp/src/server.js"],
  "env": {
    "NINJATRADER_MODE": "local",
    "NINJATRADER_LOCAL_URL": "http://localhost:7890"
  }
}
```

Restart Claude Code and verify:
```
Use nt_health_check to confirm NinjaTrader is connected.
```

---

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `Connection refused` port 7890 | NT8 not running, or Add-On disabled (Tools -> Add-Ons) |
| CS#### compile errors | Check NinjaScript Editor Output tab; file header documents every known API quirk |
| `Account not found` | Connect a Simulation account in NT8 Connections menu |
| Quote returns zeros on weekend | Normal -- market closed, no live tick data |
| Orders Rejected on weekend | Normal -- Sim broker only fills during market hours |

---

## Automated Boot

`scripts/nt8-full-boot.ps1` runs the entire sequence automatically:
launch -> Google login -> Sim mode -> compile -> enable Add-On -> verify port.

```powershell
# Edit .env with your Google account email first
powershell -ExecutionPolicy Bypass -File scripts\nt8-full-boot.ps1
```

The script also catches compile errors after F5 and stops with a clear error list
if the Add-On doesn't build cleanly.
