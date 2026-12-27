/* Reference rates of the European Central Bank from frankfurter.dev, in the shape that Lion's Unit Converter expects */
function constructError(text) { return { error: true, errorString: text }; }
function performXMLRequest(callback) {
    var request = new XMLHttpRequest();
    request.onerror = function () { callback(constructError('no rates')); };
    request.onload = function () {
        var answer;
        try { answer = JSON.parse(request.responseText); } catch (e) { callback(constructError('no rates')); return; }
        answer.rates.USD = 1;
        callback({ error: false, errorString: null, nextUpdate: Date.now() + 3 * 3600000, data: Object.keys(answer.rates).map(function (code) {
            var from = answer.rates[code], to = 1 / from;
            return { name: window.ConverterPlugin ? ConverterPlugin.currencyNameForCode(code) : code, iso: code, lastUpdated: new Date(answer.date), toBase: to, fromBase: from,
                     precision: computeSymmetricPrecision(to, from) };
        }) });
    };
    request.open('GET', 'https://api.frankfurter.dev/v1/latest?base=USD');
    request.send(null);
    return request;
}
function sortLocalizedMenuDataArray(one, other) { return new Intl.Collator().compare(one.name, other.name); }
