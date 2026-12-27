/* Prices from Yahoo Finance, in the shape that Lion's Stocks widget expects */
var kNoIntradayChartError = 'FeedError_NoIntraDayChart', kMissingTagError = 'FeedError_MissingTag';
var stockServer = 'https://query1.finance.yahoo.com/';

function constructError(text, error) { return { error: error || true, errorString: text }; }
function stockGet(url, done) {
    var request = new XMLHttpRequest();
    request.onload = function () { var data = null; try { data = JSON.parse(request.responseText); } catch (e) {} done(data); };
    request.onerror = function () { done(null); };
    request.open('GET', stockServer + url);
    request.send(null);
    return request;
}
function stockChart(symbol, range, interval, done) {
    return stockGet('v8/finance/chart/' + encodeURIComponent(symbol) + '?range=' + range + '&interval=' + interval, function (data) {
        done(data && data.chart && data.chart.result ? data.chart.result[0] : null);
    });
}
function numbers(list) { return (list || []).filter(function (n) { return typeof n === 'number'; }); }
function fetchStockData(callback, symbols) {
    var quotes = [], left = symbols.length, open = true;
    if (!left) { callback({ error: false, errorString: null, quotes: [], open: true }); return; }
    symbols.forEach(function (symbol, i) {
        stockChart(symbol, '1d', '5m', function (result) {
            var quote = { name: symbol, symbol: symbol, exchange: '', status: false, timestamp: '', price: '0', change: '0', changepercent: '0%', open: '0', high: '0', low: '0',
                          volume: '0', averagedailyvolume: '0', peratio: '0', yearrange: '0', yield: '0', marketcap: '0', link: 'https://finance.yahoo.com/quote/' + encodeURIComponent(symbol) };
            if (result) {
                var meta = result.meta, bars = result.indicators.quote[0] || {}, before = meta.chartPreviousClose || meta.previousClose, change = meta.regularMarketPrice - before;
                var regular = (meta.currentTradingPeriod || {}).regular || {}, now = Date.now() / 1000;
                quote.name = meta.shortName || meta.longName || symbol;
                quote.exchange = meta.exchangeName;
                quote.status = now >= regular.start && now < regular.end;
                quote.timestamp = String(meta.regularMarketTime);
                quote.price = meta.regularMarketPrice.toFixed(2);
                quote.change = change.toFixed(2);
                quote.changepercent = (change / before * 100).toFixed(2) + '%';
                quote.open = String((numbers(bars.open)[0] || before).toFixed(2));
                quote.high = String(meta.regularMarketDayHigh || 0);
                quote.low = String(meta.regularMarketDayLow || 0);
                quote.volume = String(meta.regularMarketVolume || 0);
                quote.yearrange = (meta.fiftyTwoWeekLow || 0) + ' - ' + (meta.fiftyTwoWeekHigh || 0);
            }
            if (!quote.status) open = false;
            quotes[i] = quote;
            if (--left === 0) callback({ error: false, errorString: null, quotes: quotes, open: open });
        });
    });
}
function fetchNewsData(callback, symbol) {
    stockGet('v1/finance/search?quotesCount=0&newsCount=10&q=' + encodeURIComponent(symbol), function (data) {
        if (!data) { callback(constructError('no news')); return; }
        callback({ error: false, errorString: null, open: true, news: (data.news || []).map(function (n) {
            return { id: n.uuid, timestamp: String(n.providerPublishTime), link: n.link, title: n.title };
        }) });
    });
}
function validateSymbol(callback, text) {
    return stockGet('v1/finance/search?quotesCount=20&newsCount=0&q=' + encodeURIComponent(text), function (data) {
        if (!data) { callback(constructError('no answer')); return; }
        callback({ error: false, errorString: null, open: true, symbols: (data.quotes || []).filter(function (q) { return q.symbol; }).map(function (q) {
            return { name: q.shortname || q.longname || q.symbol, symbol: q.symbol, exchange: q.exchDisp || q.exchange, link: 'https://finance.yahoo.com/quote/' + encodeURIComponent(q.symbol) };
        }) });
    });
}
function fetchChartData(symbol, range, callback) {
    var kinds = { '1d': ['1d', '5m'], '1w': ['5d', '30m'], '1m': ['1mo', '1d'], '3m': ['3mo', '1d'], '6m': ['6mo', '1d'], '1y': ['1y', '1d'], '2y': ['2y', '1wk'] }, kind = kinds[range] || kinds['6m'];
    return stockChart(symbol, kind[0], kind[1], function (result) {
        if (!result || !result.timestamp) { callback(constructError('no chart', range === '1d' ? kNoIntradayChartError : kMissingTagError)); return; }
        var meta = result.meta, regular = (meta.currentTradingPeriod || {}).regular || {}, close = result.indicators.quote[0].close;
        var answer = { error: false, errorString: null, data: [], gaps: [], min: null, max: null,
                       meta: { symbol: symbol, marketopen: new Date(regular.start * 1000), marketclose: new Date(regular.end * 1000), gmtoffset: (meta.gmtoffset || 0) / 3600 } };
        result.timestamp.forEach(function (time, i) {
            if (typeof close[i] !== 'number') return;
            var point = { date: new Date(time * 1000), close: close[i], timestep: time }, last = answer.data[answer.data.length - 1];
            if (range === '1d' && last && time - last.timestep > 3600) answer.gaps.push(answer.data.length);
            answer.data.push(point);
            if (!answer.min || point.close < answer.min.close) answer.min = point;
            if (!answer.max || point.close > answer.max.close) answer.max = point;
        });
        callback(answer.data.length ? answer : constructError('no chart', kMissingTagError));
    });
}
