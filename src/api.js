/**
 * NinjaTrader API — HTTP client for McpBridgeAddon (local) and NT8 Ecosystem API (cloud).
 *
 * Local mode: hits http://localhost:7890 served by McpBridgeAddon.cs inside NT8.
 * Cloud mode: hits https://api.ninjatrader.com with an Ecosystem API key.
 */

const axios = require('axios');
require('dotenv').config();

const MODE      = process.env.NINJATRADER_MODE       || 'local';
const LOCAL_URL = process.env.NINJATRADER_LOCAL_URL  || 'http://localhost:7890';
const API_KEY   = process.env.NINJATRADER_API_KEY    || '';
const CLOUD_URL = 'https://api.ninjatrader.com';
const TIMEOUT   = 10_000;

// ─── low-level request helpers ────────────────────────────────────────────────

async function local(method, endpoint, data = null) {
    try {
        const cfg = {
            method,
            url: `${LOCAL_URL}${endpoint}`,
            headers: { 'Content-Type': 'application/json' },
            timeout: TIMEOUT,
        };
        if (data) cfg.data = data;
        const res = await axios(cfg);
        return { success: true, data: res.data };
    } catch (err) {
        return { success: false, error: err.message, code: err.code };
    }
}

async function cloud(method, endpoint, data = null) {
    try {
        const cfg = {
            method,
            url: `${CLOUD_URL}${endpoint}`,
            headers: {
                Authorization: `Bearer ${API_KEY}`,
                'Content-Type': 'application/json',
            },
            timeout: TIMEOUT,
        };
        if (data) cfg.data = data;
        const res = await axios(cfg);
        return { success: true, data: res.data };
    } catch (err) {
        return {
            success: false,
            error: err.response?.data?.message ?? err.message,
        };
    }
}

function req(method, localPath, cloudPath, data = null) {
    return MODE === 'local'
        ? local(method, localPath, data)
        : cloud(method, cloudPath, data);
}

// ─── health & connection ───────────────────────────────────────────────────────

exports.healthCheck = () => req('GET', '/api/health', '/v1/health');

exports.getConnectionStatus = () =>
    MODE === 'local'
        ? local('GET', '/api/connection/status')
        : { success: false, error: 'Connection status only available in local mode' };

// ─── accounts ─────────────────────────────────────────────────────────────────

exports.getAccounts = () => req('GET', '/api/accounts', '/v1/accounts');

exports.getAccountInfo = (accountId) =>
    req('GET',
        `/api/account/${accountId || ''}`,
        `/v1/accounts/${accountId}`);

exports.getAccountBalance = (accountId) =>
    req('GET',
        `/api/account/${accountId || ''}/balance`,
        `/v1/accounts/${accountId}/balance`);

// ─── positions ────────────────────────────────────────────────────────────────

exports.getPositions = (accountId) => {
    const qs = accountId ? `?accountId=${accountId}` : '';
    return req('GET', `/api/positions${qs}`, `/v1/accounts/${accountId}/positions`);
};

exports.getPosition = (accountId, instrument) => {
    const qs = [accountId && `accountId=${accountId}`, instrument && `instrument=${encodeURIComponent(instrument)}`]
        .filter(Boolean).join('&');
    return req('GET', `/api/position?${qs}`, `/v1/accounts/${accountId}/positions?instrument=${encodeURIComponent(instrument)}`);
};

// ─── orders ───────────────────────────────────────────────────────────────────

exports.getOrders = (accountId, status) => {
    const qs = [accountId && `accountId=${accountId}`, status && `status=${status}`].filter(Boolean).join('&');
    return req('GET', `/api/orders?${qs}`, `/v1/orders?${qs}`);
};

exports.placeOrder = ({ accountId, instrument, quantity, orderType = 'Market', action = 'Buy', limitPrice, stopPrice }) =>
    req('POST', '/api/order/place', '/v1/orders', {
        accountId, instrument, quantity, orderType, action,
        ...(limitPrice ? { limitPrice } : {}),
        ...(stopPrice  ? { stopPrice  } : {}),
    });

exports.modifyOrder = (orderId, { quantity, limitPrice, stopPrice }) =>
    req('POST', '/api/order/modify', `/v1/orders/${orderId}`, {
        orderId,
        ...(quantity   ? { quantity   } : {}),
        ...(limitPrice ? { limitPrice } : {}),
        ...(stopPrice  ? { stopPrice  } : {}),
    });

exports.cancelOrder = (orderId) =>
    req('POST', '/api/order/cancel', `/v1/orders/${orderId}`, { orderId });

exports.cancelAllOrders = (accountId) =>
    req('POST', '/api/order/cancelall', '/v1/orders/cancelall', { accountId });

exports.closePosition = (accountId, instrument) =>
    local('POST', '/api/order/closeposition', { accountId, instrument });

exports.flattenAll = () => local('POST', '/api/order/flattenall');

// ─── market data ──────────────────────────────────────────────────────────────

exports.getQuote = (symbol) =>
    req('GET', `/api/quote/${encodeURIComponent(symbol)}`, `/v1/marketdata/${encodeURIComponent(symbol)}/quote`);

exports.getHistoricalBars = (symbol, interval = '1', bars = 100) =>
    req('GET',
        `/api/bars/${encodeURIComponent(symbol)}?interval=${interval}&bars=${bars}`,
        `/v1/marketdata/${encodeURIComponent(symbol)}/bars?interval=${interval}&bars=${bars}`);

exports.getMarketDepth = (symbol) =>
    req('GET',
        `/api/depth/${encodeURIComponent(symbol)}`,
        `/v1/marketdata/${encodeURIComponent(symbol)}/depth`);

exports.searchInstruments = (query) =>
    req('GET', `/api/instruments/search?q=${encodeURIComponent(query)}`, `/v1/instruments/search?q=${encodeURIComponent(query)}`);

exports.getInstrumentInfo = (symbol) =>
    req('GET', `/api/instrument/${encodeURIComponent(symbol)}`, `/v1/instruments/${encodeURIComponent(symbol)}`);

// ─── charts (local only) ──────────────────────────────────────────────────────

exports.getChartList = () =>
    MODE === 'local' ? local('GET', '/api/charts')
        : { success: false, error: 'Chart operations require local mode' };

exports.getChartState = (chartId) => {
    const qs = chartId ? `?chartId=${encodeURIComponent(chartId)}` : '';
    return MODE === 'local'
        ? local('GET', `/api/chart/state${qs}`)
        : Promise.resolve({ success: false, error: 'Chart state only available in local mode' });
};

exports.changeChartInstrument = (chartId, instrument) =>
    MODE === 'local' ? local('POST', '/api/chart/instrument', { chartId, instrument })
        : { success: false, error: 'Chart operations require local mode' };

exports.reloadChart = (chartId) =>
    MODE === 'local' ? local('POST', '/api/chart/reload', { chartId })
        : { success: false, error: 'Chart reload requires local mode' };

// ─── strategies (local only) ──────────────────────────────────────────────────

exports.getRunningStrategies = () =>
    MODE === 'local' ? local('GET', '/api/strategies/running')
        : { success: false, error: 'Strategy management requires local mode' };

exports.stopStrategy = (strategyName) =>
    MODE === 'local' ? local('POST', '/api/strategy/stop', { strategyName })
        : { success: false, error: 'Strategy management requires local mode' };

// ─── indicators (local only) ──────────────────────────────────────────────────

exports.getIndicatorValues = (symbol, indicatorName) =>
    MODE === 'local'
        ? local('GET', `/api/indicator/${encodeURIComponent(symbol)}/${encodeURIComponent(indicatorName)}`)
        : { success: false, error: 'Indicator values only available in local mode' };

// ─── exports ──────────────────────────────────────────────────────────────────

exports.mode = MODE;
