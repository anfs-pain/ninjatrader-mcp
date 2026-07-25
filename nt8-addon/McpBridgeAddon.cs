// McpBridgeAddon.cs — NinjaTrader 8 MCP HTTP Bridge  v1.2.0
//
// INSTALL:
//   1. Copy this file to:
//      Documents\NinjaTrader 8\bin\Custom\AddOns\McpBridgeAddon.cs
//   2. In NinjaTrader: NinjaScript Editor → Compile All (F5)
//   3. Tools → Add-Ons → MCP Bridge → Enable
//   4. Verify: http://localhost:7890/api/health
//
// Phase 2 additions: chart enumeration via WPF window iteration,
// strategy enumeration via ChartPanel.ChartObjects, strategy stop,
// chart state read, chart reload.

#region Using declarations
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Reflection;
using System.Text;
using System.Threading;
using NinjaTrader.Cbi;
using NinjaTrader.Data;
using NinjaTrader.NinjaScript;
#endregion

namespace NinjaTrader.NinjaScript.AddOns
{
    public class McpBridgeAddon : AddOnBase
    {
        private HttpListener  _listener;
        private Thread        _listenerThread;
        private volatile bool _running;
        private const int     PORT = 7890;

        protected override void OnStateChange()
        {
            if (State == State.SetDefaults)
            {
                Name        = "MCP Bridge";
                Description = "Exposes NT8 account/order/market-data/chart/strategy API over HTTP on localhost:" + PORT + " for Claude MCP.";
            }
            else if (State == State.Active)
            {
                StartServer();
            }
            else if (State == State.Terminated)
            {
                StopServer();
            }
        }

        // ============================================================
        //  HTTP SERVER
        // ============================================================

        private void StartServer()
        {
            try
            {
                _listener = new HttpListener();
                _listener.Prefixes.Add("http://localhost:" + PORT + "/");
                _listener.Start();
                _running = true;

                _listenerThread = new Thread(ListenLoop)
                {
                    IsBackground = true,
                    Name         = "McpBridgeListener"
                };
                _listenerThread.Start();
                Log("MCP Bridge v1.2.0 listening on port " + PORT, LogLevel.Information);
            }
            catch (Exception ex)
            {
                Log("MCP Bridge failed to start: " + ex.Message, LogLevel.Error);
            }
        }

        private void StopServer()
        {
            _running = false;
            try { _listener?.Stop(); }          catch { }
            try { _listenerThread?.Join(2000); } catch { }
            Log("MCP Bridge stopped", LogLevel.Information);
        }

        private void ListenLoop()
        {
            while (_running)
            {
                try
                {
                    var ctx = _listener.GetContext();
                    ThreadPool.QueueUserWorkItem(_ => HandleRequest(ctx));
                }
                catch (HttpListenerException)
                {
                    if (!_running) break;
                }
                catch (Exception ex)
                {
                    Log("MCP Bridge listener error: " + ex.Message, LogLevel.Error);
                }
            }
        }

        // ============================================================
        //  REQUEST DISPATCH
        // ============================================================

        private void HandleRequest(HttpListenerContext ctx)
        {
            string method   = ctx.Request.HttpMethod.ToUpperInvariant();
            string rawPath  = ctx.Request.Url.LocalPath.TrimEnd('/');
            string path     = rawPath.ToLowerInvariant(); // lowercase for route matching only
            string query  = ctx.Request.Url.Query ?? string.Empty;

            string body = string.Empty;
            if (method == "POST" || method == "PUT")
                using (var sr = new StreamReader(ctx.Request.InputStream, ctx.Request.ContentEncoding))
                    body = sr.ReadToEnd();

            string json;
            try   { json = Route(method, path, rawPath, query, body); }
            catch (Exception ex) { json = JsonError(ex.Message); }

            byte[] buf = Encoding.UTF8.GetBytes(json);
            ctx.Response.ContentType     = "application/json";
            ctx.Response.ContentLength64 = buf.Length;
            ctx.Response.Headers.Add("Access-Control-Allow-Origin", "*");
            ctx.Response.OutputStream.Write(buf, 0, buf.Length);
            ctx.Response.OutputStream.Close();
        }

        private string Route(string method, string path, string rawPath, string query, string body)
        {
            var q = ParseQuery(query);

            // ---- Utility ----
            if (path == "/api/health")             return HandleHealth();
            if (path == "/api/connection/status")  return HandleConnectionStatus();

            // ---- Accounts ----
            if (method == "GET" && path == "/api/accounts") return HandleAccounts();
            if (method == "GET" && path.StartsWith("/api/account/") && path.EndsWith("/balance"))
            {
                string id = Segment(rawPath, "/api/account/", "/balance");
                return HandleAccountBalance(id);
            }
            if (method == "GET" && path.StartsWith("/api/account/"))
            {
                string id = rawPath.Substring("/api/account/".Length);
                return HandleAccountInfo(id);
            }

            // ---- Positions ----
            if (method == "GET" && path == "/api/positions") return HandlePositions(q);
            if (method == "GET" && path == "/api/position")  return HandlePosition(q);

            // ---- Orders ----
            if (method == "GET"  && path == "/api/orders")               return HandleOrders(q);
            if (method == "POST" && path == "/api/order/place")           return HandlePlaceOrder(body);
            if (method == "POST" && path == "/api/order/modify")          return HandleModifyOrder(body);
            if (method == "POST" && path == "/api/order/cancel")          return HandleCancelOrder(body);
            if (method == "POST" && path == "/api/order/cancelall")       return HandleCancelAllOrders(body);
            if (method == "POST" && path == "/api/order/closeposition")   return HandleClosePosition(body);
            if (method == "POST" && path == "/api/order/flattenall")      return HandleFlattenAll();

            // ---- Market Data ----
            if (method == "GET" && path.StartsWith("/api/quote/"))
                return HandleQuote(Uri.UnescapeDataString(rawPath.Substring("/api/quote/".Length)));

            if (method == "GET" && path.StartsWith("/api/instrument/"))
                return HandleInstrumentInfo(Uri.UnescapeDataString(rawPath.Substring("/api/instrument/".Length)));

            if (method == "GET" && path == "/api/instruments/search")
                return HandleInstrumentSearch(q);

            if (method == "GET" && path.StartsWith("/api/bars/"))
                return HandleBars(Uri.UnescapeDataString(rawPath.Substring("/api/bars/".Length)), q);

            if (method == "GET" && path.StartsWith("/api/depth/"))
                return HandleDepth(Uri.UnescapeDataString(rawPath.Substring("/api/depth/".Length)));

            // ---- Indicators ----
            if (method == "GET" && path.StartsWith("/api/indicator/"))
            {
                string rest  = rawPath.Substring("/api/indicator/".Length);
                int    slash = rest.IndexOf('/');
                if (slash > 0)
                {
                    string sym  = Uri.UnescapeDataString(rest.Substring(0, slash));
                    string name = Uri.UnescapeDataString(rest.Substring(slash + 1));
                    return HandleIndicatorValues(sym, name);
                }
            }

            // ---- Charts ----
            if (method == "GET"  && path == "/api/charts")           return HandleChartList();
            if (method == "GET"  && path == "/api/chart/state")      return HandleChartState(q);
            if (method == "POST" && path == "/api/chart/instrument")  return HandleChartChangeInstrument(body);
            if (method == "POST" && path == "/api/chart/reload")      return HandleChartReload(body);

            // ---- Strategies ----
            if (method == "GET"  && path == "/api/strategies/running") return HandleStrategiesRunning();
            if (method == "POST" && path == "/api/strategy/stop")      return HandleStrategyStop(body);

            return JsonError("Unknown endpoint: " + path);
        }

        // ============================================================
        //  HANDLERS — UTILITY
        // ============================================================

        private string HandleHealth()
        {
            int acctCount = 0;
            foreach (Account a in Account.All) acctCount++;
            return Fmt("{{\"status\":\"ok\",\"version\":\"1.2.0\",\"port\":{0},\"accounts\":{1},\"time\":{2}}}",
                PORT, acctCount, Jstr(DateTime.UtcNow.ToString("o")));
        }

        private string HandleConnectionStatus()
        {
            var sb    = new StringBuilder("[");
            bool first = true;
            foreach (Connection conn in Connection.Connections)
            {
                if (!first) sb.Append(",");
                first = false;
                sb.Append(Fmt("{{\"name\":{0},\"status\":{1}}}",
                    Jstr(conn.Options != null ? conn.Options.Name : ""), Jstr(conn.Status.ToString())));
            }
            sb.Append("]");
            return Fmt("{{\"connections\":{0}}}", sb);
        }

        // ============================================================
        //  HANDLERS — ACCOUNTS
        // ============================================================

        private string HandleAccounts()
        {
            var sb    = new StringBuilder("[");
            bool first = true;
            foreach (Account a in Account.All)
            {
                if (!first) sb.Append(",");
                first = false;
                AppendAccount(sb, a);
            }
            sb.Append("]");
            return sb.ToString();
        }

        private string HandleAccountInfo(string id)
        {
            foreach (Account a in Account.All)
            {
                if (string.IsNullOrEmpty(id) || a.Name == id)
                {
                    var sb = new StringBuilder();
                    AppendAccount(sb, a);
                    return sb.ToString();
                }
            }
            return JsonError("Account not found: " + id);
        }

        private string HandleAccountBalance(string id)
        {
            foreach (Account a in Account.All)
            {
                if (string.IsNullOrEmpty(id) || a.Name == id)
                {
                    return Fmt("{{\"accountId\":{0},\"cashValue\":{1},\"netLiquidation\":{2},\"realizedPnL\":{3},\"unrealizedPnL\":{4},\"buyingPower\":{5}}}",
                        Jstr(a.Name),
                        D(SafeGet(a, AccountItem.CashValue)),
                        D(SafeGet(a, AccountItem.NetLiquidation)),
                        D(SafeGet(a, AccountItem.RealizedProfitLoss)),
                        D(SafeGet(a, AccountItem.UnrealizedProfitLoss)),
                        D(SafeGet(a, AccountItem.BuyingPower))
                    );
                }
            }
            return JsonError("Account not found: " + id);
        }

        // ============================================================
        //  HANDLERS — POSITIONS
        // ============================================================

        private string HandlePositions(Dictionary<string, string> q)
        {
            string accountId = Q(q, "accountid");
            var sb    = new StringBuilder("[");
            bool first = true;
            foreach (Account a in Account.All)
            {
                if (accountId != null && a.Name != accountId) continue;
                foreach (Position pos in a.Positions)
                {
                    if (!first) sb.Append(",");
                    first = false;
                    AppendPosition(sb, a, pos);
                }
            }
            sb.Append("]");
            return sb.ToString();
        }

        private string HandlePosition(Dictionary<string, string> q)
        {
            string accountId  = Q(q, "accountid");
            string instrument = Q(q, "instrument");
            foreach (Account a in Account.All)
            {
                if (accountId != null && a.Name != accountId) continue;
                foreach (Position pos in a.Positions)
                {
                    if (instrument != null && pos.Instrument.FullName != instrument) continue;
                    var sb = new StringBuilder();
                    AppendPosition(sb, a, pos);
                    return sb.ToString();
                }
            }
            return JsonError("Position not found");
        }

        // ============================================================
        //  HANDLERS — ORDERS
        // ============================================================

        private string HandleOrders(Dictionary<string, string> q)
        {
            string accountId = Q(q, "accountid");
            string status    = Q(q, "status")?.ToLowerInvariant();
            var sb    = new StringBuilder("[");
            bool first = true;
            foreach (Account a in Account.All)
            {
                if (accountId != null && a.Name != accountId) continue;
                foreach (Order o in a.Orders)
                {
                    if (status != null && o.OrderState.ToString().ToLowerInvariant() != status) continue;
                    if (!first) sb.Append(",");
                    first = false;
                    AppendOrder(sb, a, o);
                }
            }
            sb.Append("]");
            return sb.ToString();
        }

        private string HandlePlaceOrder(string body)
        {
            var    p          = ParseJson(body);
            string accountId  = GetStr(p, "accountId");
            string instrument = GetStr(p, "instrument");
            int    quantity   = GetInt(p, "quantity", 1);
            string action     = GetStr(p, "action",    "Buy");
            string orderType  = GetStr(p, "orderType", "Market");
            double limitPrice = GetDbl(p, "limitPrice");
            double stopPrice  = GetDbl(p, "stopPrice");

            if (string.IsNullOrEmpty(instrument))
                return JsonError("instrument is required");

            Account    acct = FindAccount(accountId);
            if (acct == null) return JsonError("Account not found: " + accountId);

            Instrument inst = Instrument.GetInstrument(instrument);
            if (inst == null) return JsonError("Instrument not found: " + instrument);

            OrderAction oa = action.Equals("Sell", StringComparison.OrdinalIgnoreCase)
                ? OrderAction.Sell : OrderAction.Buy;
            OrderType   ot = ParseOrderType(orderType);

            try
            {
                Order order = acct.CreateOrder(inst, oa, ot, OrderEntry.Automated, TimeInForce.Gtc,
                    quantity, limitPrice, stopPrice,
                    string.Empty, "MCP_" + DateTime.UtcNow.Ticks, Core.Globals.MaxDate, null);
                acct.Submit(new Order[] { order });
                return Fmt("{{\"success\":true,\"orderId\":{0},\"name\":{1}}}",
                    Jstr(order.OrderId), Jstr(order.Name));
            }
            catch (Exception ex)
            {
                return JsonError("Order submission failed: " + ex.Message);
            }
        }

        private string HandleModifyOrder(string body)
        {
            var    p       = ParseJson(body);
            string orderId = GetStr(p, "orderId");
            double limit   = GetDbl(p, "limitPrice");
            double stop    = GetDbl(p, "stopPrice");
            int    qty     = GetInt(p, "quantity");

            Order ord = FindOrder(orderId);
            if (ord == null) return JsonError("Order not found: " + orderId);

            double newLimit = limit > 0 ? limit : ord.LimitPrice;
            double newStop  = stop  > 0 ? stop  : ord.StopPrice;
            int    newQty   = qty   > 0 ? qty   : ord.Quantity;

            try
            {
                if (qty   > 0) ord.QuantityChanged   = newQty;
                if (limit > 0) ord.LimitPriceChanged = newLimit;
                if (stop  > 0) ord.StopPriceChanged  = newStop;
                ord.Account.Change(new Order[] { ord });
                return "{\"success\":true}";
            }
            catch (Exception ex) { return JsonError("Modify failed: " + ex.Message); }
        }

        private string HandleCancelOrder(string body)
        {
            var    p   = ParseJson(body);
            string oid = GetStr(p, "orderId");
            Order  ord = FindOrder(oid);
            if (ord == null) return JsonError("Order not found: " + oid);
            try
            {
                ord.Account.Cancel(new Order[] { ord });
                return "{\"success\":true}";
            }
            catch (Exception ex) { return JsonError("Cancel failed: " + ex.Message); }
        }

        private string HandleCancelAllOrders(string body)
        {
            var    p      = ParseJson(body);
            string acctId = GetStr(p, "accountId");
            int    count  = 0;

            foreach (Account a in Account.All)
            {
                if (!string.IsNullOrEmpty(acctId) && a.Name != acctId) continue;
                var toCancel = new List<Order>();
                foreach (Order o in a.Orders)
                    if (o.OrderState == OrderState.Working || o.OrderState == OrderState.Accepted)
                        toCancel.Add(o);
                if (toCancel.Count > 0) { a.Cancel(toCancel.ToArray()); count += toCancel.Count; }
            }
            return Fmt("{{\"success\":true,\"cancelled\":{0}}}", count);
        }

        private string HandleClosePosition(string body)
        {
            var    p      = ParseJson(body);
            string acctId = GetStr(p, "accountId");
            string sym    = GetStr(p, "instrument");

            Account acct = FindAccount(acctId);
            if (acct == null) return JsonError("Account not found: " + acctId);

            foreach (Position pos in acct.Positions)
            {
                if (pos.Instrument.FullName == sym || pos.Instrument.MasterInstrument.Name == sym)
                {
                    try
                    {
                        acct.Flatten(new Instrument[] { pos.Instrument });
                        return "{\"success\":true}";
                    }
                    catch (Exception ex) { return JsonError("Flatten failed: " + ex.Message); }
                }
            }
            return JsonError("Position not found for: " + sym);
        }

        private string HandleFlattenAll()
        {
            try
            {
                foreach (Account a in Account.All)
                {
                    var pos = new List<Position>();
                    foreach (Position p in a.Positions)
                        if (p.MarketPosition != MarketPosition.Flat) pos.Add(p);
                    if (pos.Count > 0)
                    {
                        var insts = new Instrument[pos.Count];
                        for (int i = 0; i < pos.Count; i++) insts[i] = pos[i].Instrument;
                        a.Flatten(insts);
                    }

                    var ord = new List<Order>();
                    foreach (Order o in a.Orders)
                        if (o.OrderState == OrderState.Working || o.OrderState == OrderState.Accepted)
                            ord.Add(o);
                    if (ord.Count > 0) a.Cancel(ord.ToArray());
                }
                return "{\"success\":true}";
            }
            catch (Exception ex) { return JsonError("FlattenAll failed: " + ex.Message); }
        }

        // ============================================================
        //  HANDLERS — MARKET DATA
        // ============================================================

        private string HandleQuote(string symbol)
        {
            Instrument inst = Instrument.GetInstrument(symbol);
            if (inst == null) return JsonError("Instrument not found: " + symbol);

            var md = inst.MarketData;
            if (md == null) return JsonError("No market data for: " + symbol + " -- subscribe in NT8 first");

            double bid  = md.Bid  != null ? md.Bid.Price  : 0.0;
            double ask  = md.Ask  != null ? md.Ask.Price  : 0.0;
            double last = md.Last != null ? md.Last.Price : 0.0;
            long   vol  = md.Last != null ? md.Last.Volume : 0L;
            string time = (md.Last != null && md.Last.Time != DateTime.MinValue)
                ? md.Last.Time.ToUniversalTime().ToString("o")
                : "";

            return Fmt("{{\"symbol\":{0},\"bid\":{1},\"ask\":{2},\"last\":{3},\"volume\":{4},\"time\":{5}}}",
                Jstr(symbol),
                D(bid), D(ask), D(last), vol,
                Jstr(time)
            );
        }

        private string HandleInstrumentInfo(string symbol)
        {
            Instrument inst = Instrument.GetInstrument(symbol);
            if (inst == null) return JsonError("Instrument not found: " + symbol);

            var mi = inst.MasterInstrument;
            return Fmt("{{\"name\":{0},\"fullName\":{1},\"type\":{2},\"tickSize\":{3},\"pointValue\":{4},\"exchange\":{5},\"currency\":{6}}}",
                Jstr(mi.Name), Jstr(inst.FullName),
                Jstr(mi.InstrumentType.ToString()),
                D(mi.TickSize), D(mi.PointValue),
                Jstr(""), Jstr(mi.Currency.ToString())
            );
        }

        private string HandleInstrumentSearch(Dictionary<string, string> q)
        {
            string query = (Q(q, "q") ?? string.Empty).ToLowerInvariant();
            var    sb    = new StringBuilder("[");
            bool   first = true;
            int    count = 0;
            foreach (Instrument inst in Instrument.All)
            {
                if (!inst.FullName.ToLowerInvariant().Contains(query) &&
                    !inst.MasterInstrument.Name.ToLowerInvariant().Contains(query)) continue;

                if (!first) sb.Append(",");
                first = false;
                sb.Append(Fmt("{{\"name\":{0},\"fullName\":{1},\"type\":{2},\"tickSize\":{3}}}",
                    Jstr(inst.MasterInstrument.Name), Jstr(inst.FullName),
                    Jstr(inst.MasterInstrument.InstrumentType.ToString()),
                    D(inst.MasterInstrument.TickSize)
                ));
                if (++count >= 50) break;
            }
            sb.Append("]");
            return sb.ToString();
        }

        private string HandleBars(string symbol, Dictionary<string, string> q)
        {
            string interval = Q(q, "interval") ?? "1";
            string bars     = Q(q, "bars")     ?? "100";
            return Fmt("{{\"symbol\":{0},\"interval\":{1},\"requested\":{2},\"bars\":[],\"note\":\"Historical bars require async BarsRequest — use live quote or NT8 data export for bulk history.\"}}",
                Jstr(symbol), Jstr(interval), bars);
        }

        private string HandleDepth(string symbol)
        {
            Instrument inst = Instrument.GetInstrument(symbol);
            if (inst == null) return JsonError("Instrument not found: " + symbol);
            return Fmt("{{\"symbol\":{0},\"bids\":[],\"asks\":[],\"note\":\"L2 depth requires active MarketDepth subscription\"}}",
                Jstr(symbol));
        }

        // ============================================================
        //  HANDLERS — CHARTS  (UI thread via Dispatcher)
        // ============================================================

        // Returns list of all open NT8 chart windows with instrument + timeframe.
        private string HandleChartList()
        {
            var    charts   = new List<string>();
            string dispErr  = null;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    int idx = 0;
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            // NT8 chart windows expose ChartControl via reflection if
                            // direct type cast isn't available in the Add-On assembly.
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            string sym    = GetChartSymbol(cc);
                            string period = GetChartPeriod(cc);

                            // Skip non-chart windows (no symbol = not a data-connected chart)
                            if (string.IsNullOrEmpty(sym)) continue;

                            string title = win.Title ?? ("Chart " + idx);
                            charts.Add(Fmt("{{\"id\":{0},\"title\":{1},\"symbol\":{2},\"period\":{3}}}",
                                Jstr("chart_" + idx), Jstr(title), Jstr(sym), Jstr(period)));
                            idx++;
                        }
                        catch { /* skip window on error */ }
                    }
                }, System.Windows.Threading.DispatcherPriority.Background);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null)
                return JsonError("Chart enumeration failed: " + dispErr);

            return Fmt("{{\"charts\":[{0}]}}", string.Join(",", charts));
        }

        // Returns the state of a specific chart (by id) or the first chart found.
        private string HandleChartState(Dictionary<string, string> q)
        {
            string chartId = Q(q, "chartid");
            string result  = null;
            string dispErr = null;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    int idx = 0;
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            string sym = GetChartSymbol(cc);
                            if (string.IsNullOrEmpty(sym)) continue;

                            string thisId = "chart_" + idx;
                            if (chartId != null && thisId != chartId) { idx++; continue; }

                            string period     = GetChartPeriod(cc);
                            string title      = win.Title ?? thisId;
                            var    indicators = GetChartIndicators(cc);
                            var    strategies = GetChartStrategies(cc);

                            var sbI = new StringBuilder("[");
                            bool fi = true;
                            foreach (string ind in indicators)
                            {
                                if (!fi) sbI.Append(","); fi = false;
                                sbI.Append(Jstr(ind));
                            }
                            sbI.Append("]");

                            var sbS = new StringBuilder("[");
                            bool fs = true;
                            foreach (string st in strategies)
                            {
                                if (!fs) sbS.Append(","); fs = false;
                                sbS.Append(Jstr(st));
                            }
                            sbS.Append("]");

                            result = Fmt("{{\"id\":{0},\"title\":{1},\"symbol\":{2},\"period\":{3},\"indicators\":{4},\"strategies\":{5}}}",
                                Jstr(thisId), Jstr(title), Jstr(sym), Jstr(period), sbI, sbS);
                            break;
                        }
                        catch { idx++; }
                    }
                }, System.Windows.Threading.DispatcherPriority.Background);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null) return JsonError("Chart state failed: " + dispErr);
            if (result == null)  return JsonError("No chart found" + (chartId != null ? ": " + chartId : " — open a chart in NT8 first"));
            return result;
        }

        // Changes the primary instrument on a chart — equivalent to right-click → Data Series.
        private string HandleChartChangeInstrument(string body)
        {
            var    p       = ParseJson(body);
            string chartId = GetStr(p, "chartId");
            string newSym  = GetStr(p, "instrument");

            if (string.IsNullOrEmpty(newSym))
                return JsonError("instrument is required");

            // Verify the instrument exists before touching the chart
            Instrument inst = Instrument.GetInstrument(newSym);
            if (inst == null) return JsonError("Instrument not found in NT8: " + newSym);

            string dispErr = null;
            bool   changed = false;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    int idx = 0;
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            string sym = GetChartSymbol(cc);
                            if (string.IsNullOrEmpty(sym)) continue;

                            string thisId = "chart_" + idx;
                            if (chartId != null && thisId != chartId) { idx++; continue; }

                            // NT8 does not expose a public SetInstrument() on ChartControl.
                            // The most reliable path is to call Reload() after writing a
                            // new BarsRequest — but BarsRequest instrument is set at startup.
                            // For now, emit the ATI command via File if ATI path exists, else
                            // return instructions for the user to do it manually until NT8
                            // exposes a public chart-data-series mutation API.

                            // Try to invoke SetInstrument via reflection (may exist in some NT8 versions)
                            MethodInfo setInst = cc.GetType().GetMethod("SetInstrument",
                                BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                            if (setInst != null)
                            {
                                setInst.Invoke(cc, new object[] { inst });
                                // After setting, trigger reload
                                InvokeChartReload(cc);
                                changed = true;
                            }
                            break;
                        }
                        catch { idx++; }
                    }
                }, System.Windows.Threading.DispatcherPriority.Normal);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null) return JsonError("Chart instrument change error: " + dispErr);

            if (!changed)
            {
                // NT8 does not expose a public chart instrument mutation API.
                // The workaround: write a continuous contract in your indicators
                // using "NQ ##-##" so no quarterly roll is ever needed.
                return Fmt("{{\"success\":false,\"instrument\":{0},\"note\":\"NT8 does not expose a public SetInstrument API on ChartControl. Workaround: use continuous contract notation (e.g. NQ ##-##) in your NinjaScript indicators so the symbol never needs manual updating.\"}}", Jstr(newSym));
            }

            return Fmt("{{\"success\":true,\"instrument\":{0}}}", Jstr(newSym));
        }

        // Reloads (F5) a specific chart or the first chart found.
        private string HandleChartReload(string body)
        {
            var    p       = ParseJson(body);
            string chartId = GetStr(p, "chartId");

            string dispErr = null;
            bool   reloaded = false;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    int idx = 0;
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            if (string.IsNullOrEmpty(GetChartSymbol(cc))) continue;

                            string thisId = "chart_" + idx;
                            if (chartId != null && thisId != chartId) { idx++; continue; }

                            reloaded = InvokeChartReload(cc);
                            break;
                        }
                        catch { idx++; }
                    }
                }, System.Windows.Threading.DispatcherPriority.Normal);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null)  return JsonError("Chart reload error: " + dispErr);
            if (!reloaded)        return JsonError("Chart not found or reload method unavailable" + (chartId != null ? ": " + chartId : ""));
            return "{\"success\":true}";
        }

        // ============================================================
        //  HANDLERS — STRATEGIES
        // ============================================================

        private string HandleStrategiesRunning()
        {
            var    strats  = new List<string>();
            string dispErr = null;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    int chartIdx = 0;
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            string sym = GetChartSymbol(cc);
                            if (string.IsNullOrEmpty(sym)) continue;

                            string chartId = "chart_" + chartIdx;
                            foreach (string s in GetChartStrategies(cc))
                            {
                                strats.Add(Fmt("{{\"name\":{0},\"chartId\":{1},\"symbol\":{2},\"state\":\"Running\"}}",
                                    Jstr(s), Jstr(chartId), Jstr(sym)));
                            }
                            chartIdx++;
                        }
                        catch { }
                    }
                }, System.Windows.Threading.DispatcherPriority.Background);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null) return JsonError("Strategy enumeration failed: " + dispErr);
            return Fmt("{{\"strategies\":[{0}]}}", string.Join(",", strats));
        }

        private string HandleStrategyStop(string body)
        {
            var    p       = ParseJson(body);
            string name    = GetStr(p, "strategyName");
            if (string.IsNullOrEmpty(name)) return JsonError("strategyName is required");

            string dispErr = null;
            bool   stopped = false;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            // ChartControl.ChartPanels → each panel's ChartObjects → filter StrategyBase
                            object panels = GetProperty(cc, "ChartPanels");
                            if (panels == null) continue;

                            foreach (object panel in (System.Collections.IEnumerable)panels)
                            {
                                object objs = GetProperty(panel, "ChartObjects");
                                if (objs == null) continue;

                                foreach (object obj in (System.Collections.IEnumerable)objs)
                                {
                                    if (obj == null) continue;
                                    string typeName = obj.GetType().Name;
                                    if (!typeName.Equals(name, StringComparison.OrdinalIgnoreCase) &&
                                        !typeName.Contains(name)) continue;

                                    // Call SetState(State.Terminated) to stop the strategy
                                    MethodInfo setState = obj.GetType().GetMethod("SetState",
                                        BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                                    if (setState != null)
                                    {
                                        setState.Invoke(obj, new object[] { State.Terminated });
                                        stopped = true;
                                    }
                                }
                                if (stopped) break;
                            }
                            if (stopped) break;
                        }
                        catch { }
                    }
                }, System.Windows.Threading.DispatcherPriority.Normal);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null) return JsonError("Strategy stop error: " + dispErr);
            if (!stopped)        return JsonError("Strategy not found: " + name + " — check nt_strategies_running for exact class names");
            return Fmt("{{\"success\":true,\"strategyName\":{0}}}", Jstr(name));
        }

        // ============================================================
        //  HANDLERS — INDICATORS
        // ============================================================

        private string HandleIndicatorValues(string symbol, string indicatorName)
        {
            var    values  = new List<string>();
            string dispErr = null;

            try
            {
                System.Windows.Application.Current.Dispatcher.Invoke(() =>
                {
                    foreach (System.Windows.Window win in System.Windows.Application.Current.Windows)
                    {
                        try
                        {
                            PropertyInfo ccProp = win.GetType().GetProperty("ChartControl",
                                BindingFlags.Public | BindingFlags.Instance);
                            if (ccProp == null) continue;

                            object cc = ccProp.GetValue(win);
                            if (cc == null) continue;

                            string sym = GetChartSymbol(cc);
                            if (string.IsNullOrEmpty(sym)) continue;
                            if (!string.IsNullOrEmpty(symbol) &&
                                !sym.StartsWith(symbol, StringComparison.OrdinalIgnoreCase)) continue;

                            object panels = GetProperty(cc, "ChartPanels");
                            if (panels == null) continue;

                            foreach (object panel in (System.Collections.IEnumerable)panels)
                            {
                                object objs = GetProperty(panel, "ChartObjects");
                                if (objs == null) continue;

                                foreach (object obj in (System.Collections.IEnumerable)objs)
                                {
                                    if (obj == null) continue;
                                    string typeName = obj.GetType().Name;
                                    if (!typeName.Equals(indicatorName, StringComparison.OrdinalIgnoreCase) &&
                                        !typeName.Contains(indicatorName)) continue;

                                    // Try to read Values[0][0] — the current bar's primary series value
                                    object valSeries = GetProperty(obj, "Values");
                                    if (valSeries != null)
                                    {
                                        int seriesIdx = 0;
                                        foreach (object series in (System.Collections.IEnumerable)valSeries)
                                        {
                                            try
                                            {
                                                // Series[0] = current bar value
                                                PropertyInfo indexer = series.GetType().GetProperty("Item",
                                                    new[] { typeof(int) });
                                                if (indexer != null)
                                                {
                                                    object val = indexer.GetValue(series, new object[] { 0 });
                                                    if (val != null)
                                                        values.Add(Fmt("{{\"series\":{0},\"value\":{1}}}",
                                                            seriesIdx,
                                                            D(Convert.ToDouble(val))));
                                                }
                                            }
                                            catch { }
                                            seriesIdx++;
                                        }
                                    }
                                    break;
                                }
                            }
                        }
                        catch { }
                    }
                }, System.Windows.Threading.DispatcherPriority.Background);
            }
            catch (Exception ex)
            {
                dispErr = ex.Message;
            }

            if (dispErr != null) return JsonError("Indicator values error: " + dispErr);

            if (values.Count == 0)
                return Fmt("{{\"symbol\":{0},\"indicator\":{1},\"values\":null,\"note\":\"Indicator not found on any open chart — ensure it is visible and chart is open\"}}",
                    Jstr(symbol), Jstr(indicatorName));

            return Fmt("{{\"symbol\":{0},\"indicator\":{1},\"values\":[{2}]}}",
                Jstr(symbol), Jstr(indicatorName), string.Join(",", values));
        }

        // ============================================================
        //  CHART UI HELPERS  (called on Dispatcher thread)
        // ============================================================

        // Get the primary instrument symbol from a ChartControl object via reflection.
        private static string GetChartSymbol(object cc)
        {
            try
            {
                // ChartControl.Bars.Instrument.FullName
                object bars = GetProperty(cc, "Bars");
                if (bars != null)
                {
                    object inst = GetProperty(bars, "Instrument");
                    if (inst != null) return GetProperty(inst, "FullName") as string ?? "";
                }
                // Fallback: BarsArray[0].Instrument.FullName
                object barsArr = GetProperty(cc, "BarsArray");
                if (barsArr != null)
                {
                    object[] arr = ToArray(barsArr);
                    if (arr != null && arr.Length > 0)
                    {
                        object inst = GetProperty(arr[0], "Instrument");
                        if (inst != null) return GetProperty(inst, "FullName") as string ?? "";
                    }
                }
            }
            catch { }
            return string.Empty;
        }

        // Get the timeframe/period string from a ChartControl object.
        private static string GetChartPeriod(object cc)
        {
            try
            {
                object period = GetProperty(cc, "BarsPeriod");
                if (period != null) return period.ToString();

                object bars = GetProperty(cc, "Bars");
                if (bars != null)
                {
                    object bp = GetProperty(bars, "BarsPeriod");
                    if (bp != null) return bp.ToString();
                }
            }
            catch { }
            return string.Empty;
        }

        // Get indicator class names from a ChartControl's panels.
        private static List<string> GetChartIndicators(object cc)
        {
            var result = new List<string>();
            try
            {
                object panels = GetProperty(cc, "ChartPanels");
                if (panels == null) return result;
                foreach (object panel in (System.Collections.IEnumerable)panels)
                {
                    object objs = GetProperty(panel, "ChartObjects");
                    if (objs == null) continue;
                    foreach (object obj in (System.Collections.IEnumerable)objs)
                    {
                        if (obj == null) continue;
                        // IndicatorBase derives from NinjaScriptBase — check for Indicator base type
                        if (IsIndicatorType(obj))
                            result.Add(obj.GetType().Name);
                    }
                }
            }
            catch { }
            return result;
        }

        // Get strategy class names from a ChartControl's panels.
        private static List<string> GetChartStrategies(object cc)
        {
            var result = new List<string>();
            try
            {
                object panels = GetProperty(cc, "ChartPanels");
                if (panels == null) return result;
                foreach (object panel in (System.Collections.IEnumerable)panels)
                {
                    object objs = GetProperty(panel, "ChartObjects");
                    if (objs == null) continue;
                    foreach (object obj in (System.Collections.IEnumerable)objs)
                    {
                        if (obj == null) continue;
                        if (IsStrategyType(obj))
                            result.Add(obj.GetType().Name);
                    }
                }
            }
            catch { }
            return result;
        }

        // Invoke Reload/ForceRefresh on a ChartControl (equivalent of F5).
        private static bool InvokeChartReload(object cc)
        {
            foreach (string name in new[] { "Reload", "ForceRefresh", "Refresh", "InitializeChartPanels" })
            {
                try
                {
                    MethodInfo m = cc.GetType().GetMethod(name,
                        BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance,
                        null, Type.EmptyTypes, null);
                    if (m != null) { m.Invoke(cc, null); return true; }
                }
                catch { }
            }
            return false;
        }

        // Returns true if obj inherits IndicatorBase (not Strategy).
        private static bool IsIndicatorType(object obj)
        {
            Type t = obj.GetType();
            while (t != null)
            {
                if (t.Name == "IndicatorBase") return true;
                if (t.Name == "StrategyBase")  return false; // strategies inherit elsewhere
                t = t.BaseType;
            }
            return false;
        }

        // Returns true if obj inherits StrategyBase.
        private static bool IsStrategyType(object obj)
        {
            Type t = obj.GetType();
            while (t != null)
            {
                if (t.Name == "StrategyBase") return true;
                t = t.BaseType;
            }
            return false;
        }

        // ============================================================
        //  REFLECTION HELPERS
        // ============================================================

        private static object GetProperty(object obj, string name)
        {
            if (obj == null) return null;
            try
            {
                PropertyInfo p = obj.GetType().GetProperty(name,
                    BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance);
                return p?.GetValue(obj);
            }
            catch { return null; }
        }

        private static object[] ToArray(object enumerable)
        {
            if (enumerable == null) return null;
            var list = new List<object>();
            foreach (object o in (System.Collections.IEnumerable)enumerable) list.Add(o);
            return list.ToArray();
        }

        // ============================================================
        //  NT8 HELPERS
        // ============================================================

        private void AppendAccount(StringBuilder sb, Account a)
        {
            sb.Append(Fmt(
                "{{\"name\":{0},\"connection\":{1},\"cashValue\":{2},\"netLiquidation\":{3},\"realizedPnL\":{4},\"unrealizedPnL\":{5},\"buyingPower\":{6},\"openPositions\":{7}}}",
                Jstr(a.Name),
                Jstr(a.Connection != null && a.Connection.Options != null ? a.Connection.Options.Name : ""),
                D(SafeGet(a, AccountItem.CashValue)),
                D(SafeGet(a, AccountItem.NetLiquidation)),
                D(SafeGet(a, AccountItem.RealizedProfitLoss)),
                D(SafeGet(a, AccountItem.UnrealizedProfitLoss)),
                D(SafeGet(a, AccountItem.BuyingPower)),
                CountPositions(a)
            ));
        }

        private void AppendPosition(StringBuilder sb, Account a, Position pos)
        {
            sb.Append(Fmt(
                "{{\"accountId\":{0},\"instrument\":{1},\"quantity\":{2},\"marketPosition\":{3},\"averagePrice\":{4},\"unrealizedPnL\":{5}}}",
                Jstr(a.Name),
                Jstr(pos.Instrument.FullName),
                pos.Quantity,
                Jstr(pos.MarketPosition.ToString()),
                D(pos.AveragePrice),
                D(0.0)
            ));
        }

        private void AppendOrder(StringBuilder sb, Account a, Order o)
        {
            sb.Append(Fmt(
                "{{\"id\":{0},\"name\":{1},\"accountId\":{2},\"instrument\":{3},\"action\":{4},\"type\":{5},\"quantity\":{6},\"limitPrice\":{7},\"stopPrice\":{8},\"state\":{9},\"filled\":{10},\"avgFillPrice\":{11}}}",
                Jstr(o.OrderId),
                Jstr(o.Name),
                Jstr(a.Name),
                Jstr(o.Instrument?.FullName ?? ""),
                Jstr(o.OrderAction.ToString()),
                Jstr(o.OrderType.ToString()),
                o.Quantity,
                D(o.LimitPrice),
                D(o.StopPrice),
                Jstr(o.OrderState.ToString()),
                o.Filled,
                D(o.AverageFillPrice)
            ));
        }

        private static double SafeGet(Account a, AccountItem item)
        {
            try   { return a.Get(item, Currency.UsDollar); }
            catch { return 0; }
        }

        private static int CountPositions(Account a)
        {
            int n = 0;
            foreach (Position p in a.Positions)
                if (p.MarketPosition != MarketPosition.Flat) n++;
            return n;
        }

        private Account FindAccount(string id)
        {
            foreach (Account a in Account.All)
                if (string.IsNullOrEmpty(id) || a.Name == id) return a;
            return null;
        }

        private Order FindOrder(string id)
        {
            foreach (Account a in Account.All)
            {
                foreach (Order o in a.Orders)
                    if (o.OrderId == id || o.Name == id) return o;
            }
            return null;
        }

        private static OrderType ParseOrderType(string s)
        {
            switch ((s ?? string.Empty).ToLowerInvariant())
            {
                case "limit":     return OrderType.Limit;
                case "stop":      return OrderType.StopMarket;
                case "stoplimit": return OrderType.StopLimit;
                default:          return OrderType.Market;
            }
        }

        // ============================================================
        //  JSON HELPERS
        // ============================================================

        private static string Jstr(string s)
        {
            if (s == null) return "null";
            return "\"" + s
                .Replace("\\", "\\\\")
                .Replace("\"", "\\\"")
                .Replace("\r", "")
                .Replace("\n", "") + "\"";
        }

        private static string D(double v)
            => v.ToString("F4", System.Globalization.CultureInfo.InvariantCulture);

        private static string Fmt(string fmt, params object[] args)
            => string.Format(System.Globalization.CultureInfo.InvariantCulture, fmt, args);

        private static string JsonError(string msg)
            => "{\"success\":false,\"error\":" + Jstr(msg) + "}";

        // ============================================================
        //  QUERY / BODY PARSERS
        // ============================================================

        private static Dictionary<string, string> ParseQuery(string qs)
        {
            var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(qs)) return d;
            foreach (string pair in qs.TrimStart('?').Split('&'))
            {
                int eq = pair.IndexOf('=');
                if (eq < 0) continue;
                d[Uri.UnescapeDataString(pair.Substring(0, eq))] =
                    Uri.UnescapeDataString(pair.Substring(eq + 1));
            }
            return d;
        }

        private static Dictionary<string, string> ParseJson(string json)
        {
            var d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrWhiteSpace(json)) return d;
            json = json.Trim().TrimStart('{').TrimEnd('}');
            int i = 0;
            while (i < json.Length)
            {
                int ks = json.IndexOf('"', i); if (ks < 0) break;
                int ke = json.IndexOf('"', ks + 1); if (ke < 0) break;
                string key = json.Substring(ks + 1, ke - ks - 1);

                int colon = json.IndexOf(':', ke); if (colon < 0) break;
                i = colon + 1;
                while (i < json.Length && json[i] == ' ') i++;
                if (i >= json.Length) break;

                string val;
                if (json[i] == '"')
                {
                    int vs = i + 1, ve = vs;
                    while (ve < json.Length)
                    {
                        ve = json.IndexOf('"', ve);
                        if (ve < 0) { ve = json.Length; break; }
                        if (ve > 0 && json[ve - 1] == '\\') { ve++; continue; }
                        break;
                    }
                    val = json.Substring(vs, ve - vs).Replace("\\\"", "\"");
                    i   = ve + 1;
                }
                else
                {
                    int end = json.IndexOfAny(new[] { ',', '}', '\n' }, i);
                    val = (end < 0 ? json.Substring(i) : json.Substring(i, end - i)).Trim();
                    i   = end < 0 ? json.Length : end + 1;
                }
                d[key] = val;
            }
            return d;
        }

        private static string Q(Dictionary<string, string> d, string k)
            => d.ContainsKey(k) ? d[k] : null;

        private static string GetStr(Dictionary<string, string> d, string k, string def = null)
            => d.ContainsKey(k) ? d[k] : def;

        private static int GetInt(Dictionary<string, string> d, string k, int def = 0)
        {
            if (!d.ContainsKey(k)) return def;
            return int.TryParse(d[k], out int v) ? v : def;
        }

        private static double GetDbl(Dictionary<string, string> d, string k, double def = 0)
        {
            if (!d.ContainsKey(k)) return def;
            return double.TryParse(d[k],
                System.Globalization.NumberStyles.Any,
                System.Globalization.CultureInfo.InvariantCulture, out double v) ? v : def;
        }

        private static string Segment(string path, string prefix, string suffix)
        {
            int start = prefix.Length;
            int end   = path.Length - suffix.Length;
            return path.Substring(start, end - start);
        }
    }
}
