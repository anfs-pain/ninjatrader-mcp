#!/usr/bin/env node
/**
 * NinjaTrader MCP Server — Claude Code integration
 *
 * Bridges Claude Code to NinjaTrader 8 via McpBridgeAddon (local) or NT8 Ecosystem API (cloud).
 * Exposes 30+ tools covering: health, connections, accounts, positions, orders,
 * market data, charts, strategies, and indicators.
 *
 * Protocol: JSON-RPC 2.0 over stdio (MCP spec 2024-11-05)
 */

const readline = require('readline');
const api      = require('./api');

const rl = readline.createInterface({ input: process.stdin, terminal: false });
let buf  = '';

rl.on('line', line => {
    if (!line.trim()) return;
    buf += line;
    try {
        const msg = JSON.parse(buf);
        buf = '';
        handle(msg).catch(err => console.error('Handler error:', err));
    } catch (_) { /* keep buffering */ }
});

async function handle(msg) {
    const { method, id, params } = msg;

    switch (method) {
        case 'initialize':
            send(id, {
                protocolVersion: '2024-11-05',
                capabilities:    { tools: {} },
                serverInfo:      { name: 'ninjatrader-mcp', version: '1.2.0' },
            });
            break;

        case 'tools/list':
            send(id, { tools: TOOLS });
            break;

        case 'tools/call':
            await callTool(id, params);
            break;

        case 'notifications/initialized':
            break;

        default:
            console.error('Unknown method:', method);
    }
}

async function callTool(id, { name, arguments: a = {} }) {
    try {
        const result = await dispatch(name, a);
        send(id, { content: [{ type: 'text', text: JSON.stringify(result, null, 2) }] });
    } catch (err) {
        send(id, {
            content: [{ type: 'text', text: JSON.stringify({ success: false, error: err.message }) }],
            isError: true,
        });
    }
}

function send(id, result) {
    // MCP response must include jsonrpc + id at top level
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id, result }) + '\n');
}

// ─── TOOL DISPATCH ────────────────────────────────────────────────────────────

async function dispatch(name, a) {
    switch (name) {
        // ── Health & connection ──────────────────────────────────────────────
        case 'nt_health_check':        return api.healthCheck();
        case 'nt_connection_status':   return api.getConnectionStatus();

        // ── Accounts ────────────────────────────────────────────────────────
        case 'nt_accounts':            return api.getAccounts();
        case 'nt_account_info':        return api.getAccountInfo(a.accountId);
        case 'nt_account_balance':     return api.getAccountBalance(a.accountId);

        // ── Positions ───────────────────────────────────────────────────────
        case 'nt_positions':           return api.getPositions(a.accountId);
        case 'nt_position':            return api.getPosition(a.accountId, a.instrument);

        // ── Orders ──────────────────────────────────────────────────────────
        case 'nt_orders':              return api.getOrders(a.accountId, a.status);
        case 'nt_place_order':         return api.placeOrder(a);
        case 'nt_modify_order':        return api.modifyOrder(a.orderId, a);
        case 'nt_cancel_order':        return api.cancelOrder(a.orderId);
        case 'nt_cancel_all_orders':   return api.cancelAllOrders(a.accountId);
        case 'nt_close_position':      return api.closePosition(a.accountId, a.instrument);
        case 'nt_flatten_all':         return api.flattenAll();

        // ── Market data ─────────────────────────────────────────────────────
        case 'nt_quote':               return api.getQuote(a.symbol);
        case 'nt_historical_bars':     return api.getHistoricalBars(a.symbol, a.interval, a.bars);
        case 'nt_market_depth':        return api.getMarketDepth(a.symbol);
        case 'nt_search_instruments':  return api.searchInstruments(a.query);
        case 'nt_instrument_info':     return api.getInstrumentInfo(a.symbol);

        // ── Charts (local only) ─────────────────────────────────────────────
        case 'nt_chart_list':          return api.getChartList();
        case 'nt_chart_state':         return api.getChartState(a.chartId);
        case 'nt_chart_instrument':    return api.changeChartInstrument(a.chartId, a.instrument);
        case 'nt_chart_reload':        return api.reloadChart(a.chartId);

        // ── Strategies (local only) ──────────────────────────────────────────
        case 'nt_strategies_running':  return api.getRunningStrategies();
        case 'nt_strategy_stop':       return api.stopStrategy(a.strategyName);

        // ── Indicators (local only) ──────────────────────────────────────────
        case 'nt_indicator_values':    return api.getIndicatorValues(a.symbol, a.indicatorName);

        default:
            return { success: false, error: `Unknown tool: ${name}` };
    }
}

// ─── TOOL DEFINITIONS ─────────────────────────────────────────────────────────

const TOOLS = [
    // ── Health & connection ────────────────────────────────────────────────────
    {
        name:        'nt_health_check',
        description: 'Verify the McpBridgeAddon is running inside NinjaTrader and return account count.',
        inputSchema: { type: 'object', properties: {} },
    },
    {
        name:        'nt_connection_status',
        description: 'Get the status of all broker connections in NinjaTrader (Connected / Disconnected / Connecting). Local mode only.',
        inputSchema: { type: 'object', properties: {} },
    },

    // ── Accounts ──────────────────────────────────────────────────────────────
    {
        name:        'nt_accounts',
        description: 'List all trading accounts in NinjaTrader with balances and open position counts.',
        inputSchema: { type: 'object', properties: {} },
    },
    {
        name:        'nt_account_info',
        description: 'Get full details for a specific account (name, connection, P&L, buying power).',
        inputSchema: {
            type: 'object',
            properties: {
                accountId: { type: 'string', description: 'Account name (e.g. "Sim101"). Omit to get the first account.' },
            },
        },
    },
    {
        name:        'nt_account_balance',
        description: 'Get cash value, net liquidation, realized P&L, unrealized P&L, and buying power for an account.',
        inputSchema: {
            type: 'object',
            properties: {
                accountId: { type: 'string', description: 'Account name. Omit for first account.' },
            },
        },
    },

    // ── Positions ─────────────────────────────────────────────────────────────
    {
        name:        'nt_positions',
        description: 'List all open positions across all accounts (or a specific account).',
        inputSchema: {
            type: 'object',
            properties: {
                accountId: { type: 'string', description: 'Filter to a specific account. Omit for all.' },
            },
        },
    },
    {
        name:        'nt_position',
        description: 'Get a specific position by account and instrument.',
        inputSchema: {
            type: 'object',
            properties: {
                accountId:  { type: 'string', description: 'Account name.' },
                instrument: { type: 'string', description: 'Full instrument name, e.g. "ES 09-26".' },
            },
        },
    },

    // ── Orders ────────────────────────────────────────────────────────────────
    {
        name:        'nt_orders',
        description: 'List orders, optionally filtered by account and/or status (Working, Accepted, Filled, Cancelled, Rejected).',
        inputSchema: {
            type: 'object',
            properties: {
                accountId: { type: 'string' },
                status:    { type: 'string', enum: ['Working', 'Accepted', 'Filled', 'Cancelled', 'Rejected'] },
            },
        },
    },
    {
        name:        'nt_place_order',
        description: 'Place a new order (Market, Limit, Stop, or StopLimit) for any instrument.',
        inputSchema: {
            type: 'object',
            required: ['instrument', 'quantity', 'action'],
            properties: {
                accountId:  { type: 'string',  description: 'Account name. Uses first account if omitted.' },
                instrument: { type: 'string',  description: 'Symbol, e.g. "NQ 09-26".' },
                quantity:   { type: 'number',  description: 'Number of contracts.' },
                action:     { type: 'string',  enum: ['Buy', 'Sell'] },
                orderType:  { type: 'string',  enum: ['Market', 'Limit', 'Stop', 'StopLimit'], default: 'Market' },
                limitPrice: { type: 'number',  description: 'Required for Limit and StopLimit.' },
                stopPrice:  { type: 'number',  description: 'Required for Stop and StopLimit.' },
            },
        },
    },
    {
        name:        'nt_modify_order',
        description: 'Modify an existing working order — change quantity, limit price, or stop price.',
        inputSchema: {
            type: 'object',
            required: ['orderId'],
            properties: {
                orderId:    { type: 'string' },
                quantity:   { type: 'number' },
                limitPrice: { type: 'number' },
                stopPrice:  { type: 'number' },
            },
        },
    },
    {
        name:        'nt_cancel_order',
        description: 'Cancel a specific working order by its ID.',
        inputSchema: {
            type: 'object',
            required: ['orderId'],
            properties: { orderId: { type: 'string' } },
        },
    },
    {
        name:        'nt_cancel_all_orders',
        description: 'Cancel all working orders for an account (or all accounts).',
        inputSchema: {
            type: 'object',
            properties: {
                accountId: { type: 'string', description: 'Omit to cancel across all accounts.' },
            },
        },
    },
    {
        name:        'nt_close_position',
        description: 'Flatten (close) a specific position by instrument. Submits a market order at NT8 side.',
        inputSchema: {
            type: 'object',
            required: ['instrument'],
            properties: {
                accountId:  { type: 'string' },
                instrument: { type: 'string', description: 'Full instrument name, e.g. "NQ 09-26".' },
            },
        },
    },
    {
        name:        'nt_flatten_all',
        description: 'EMERGENCY STOP — flatten all open positions and cancel all working orders across all accounts.',
        inputSchema: { type: 'object', properties: {} },
    },

    // ── Market data ───────────────────────────────────────────────────────────
    {
        name:        'nt_quote',
        description: 'Get the current bid, ask, last price, and volume for an instrument. Requires the instrument to be subscribed in NT8.',
        inputSchema: {
            type: 'object',
            required: ['symbol'],
            properties: {
                symbol: { type: 'string', description: 'Instrument name, e.g. "NQ 09-26".' },
            },
        },
    },
    {
        name:        'nt_historical_bars',
        description: 'Request historical OHLCV bars. Note: NT8 historical bars are async — returns a placeholder; use nt_quote for live data.',
        inputSchema: {
            type: 'object',
            required: ['symbol'],
            properties: {
                symbol:   { type: 'string' },
                interval: { type: 'string', default: '1', description: 'Bar interval: 1, 5, 15, 60, D.' },
                bars:     { type: 'number', default: 100 },
            },
        },
    },
    {
        name:        'nt_market_depth',
        description: 'Get the Level 2 order book for an instrument. Requires L2 subscription in NT8.',
        inputSchema: {
            type: 'object',
            required: ['symbol'],
            properties: { symbol: { type: 'string' } },
        },
    },
    {
        name:        'nt_search_instruments',
        description: 'Search for instruments by name or symbol (returns up to 50 matches from NT8 instrument database).',
        inputSchema: {
            type: 'object',
            required: ['query'],
            properties: { query: { type: 'string' } },
        },
    },
    {
        name:        'nt_instrument_info',
        description: 'Get instrument details: tick size, point value, exchange, currency, instrument type.',
        inputSchema: {
            type: 'object',
            required: ['symbol'],
            properties: { symbol: { type: 'string', description: 'Full instrument name, e.g. "ES 09-26".' } },
        },
    },

    // ── Charts ────────────────────────────────────────────────────────────────
    {
        name:        'nt_chart_list',
        description: 'List all open chart windows in NinjaTrader with their symbol, timeframe, and chart ID. Local mode only.',
        inputSchema: { type: 'object', properties: {} },
    },
    {
        name:        'nt_chart_state',
        description: 'Get current chart state — symbol, timeframe, indicators, and strategies. Use nt_chart_list first to get chart IDs. Local mode only.',
        inputSchema: {
            type: 'object',
            properties: {
                chartId: { type: 'string', description: 'Chart ID from nt_chart_list (e.g. "chart_0"). Omit for first chart.' },
            },
        },
    },
    {
        name:        'nt_chart_instrument',
        description: '[Phase 2] Change the primary instrument on a chart (equivalent of right-click → Data Series → change symbol). Use for quarterly futures rolls. Local mode only.',
        inputSchema: {
            type: 'object',
            required: ['instrument'],
            properties: {
                chartId:    { type: 'string', description: 'Chart window ID from nt_chart_list.' },
                instrument: { type: 'string', description: 'New instrument, e.g. "NQ 09-26".' },
            },
        },
    },
    {
        name:        'nt_chart_reload',
        description: '[Phase 2] Reload all NinjaScript on a chart (equivalent of pressing F5). Use after changing data series. Local mode only.',
        inputSchema: {
            type: 'object',
            properties: {
                chartId: { type: 'string', description: 'Chart window ID from nt_chart_list. Omit to reload active chart.' },
            },
        },
    },

    // ── Strategies ────────────────────────────────────────────────────────────
    {
        name:        'nt_strategies_running',
        description: 'List all currently running NinjaScript strategies with their state, chart ID, and symbol. Local mode only.',
        inputSchema: { type: 'object', properties: {} },
    },
    {
        name:        'nt_strategy_stop',
        description: 'Stop a running NinjaScript strategy by class name. Use nt_strategies_running first to get exact names. Local mode only.',
        inputSchema: {
            type: 'object',
            required: ['strategyName'],
            properties: {
                strategyName: { type: 'string', description: 'Strategy class name, e.g. "VariantFStrategy".' },
            },
        },
    },

    // ── Indicators ────────────────────────────────────────────────────────────
    {
        name:        'nt_indicator_values',
        description: 'Read the current output series values of a NinjaScript indicator on an open chart. Local mode only.',
        inputSchema: {
            type: 'object',
            required: ['symbol', 'indicatorName'],
            properties: {
                symbol:        { type: 'string', description: 'Instrument on the chart.' },
                indicatorName: { type: 'string', description: 'Indicator class name, e.g. "VariantFDataWriter".' },
            },
        },
    },
];

// ─── STARTUP ──────────────────────────────────────────────────────────────────

console.error(`NinjaTrader MCP v1.2.0 — mode: ${api.mode} — ${TOOLS.length} tools loaded`);
