/* Flights from adsb.lol, in the shape that Lion's Flight Tracker expects. It knows routes and the planes that its receivers
   hear now, but no timetables: take-off is read from the path flown so far, or else worked out from the distance like the landing. */
var DASH_STR = '- - - -';
var planeServer = 'https://api.adsb.lol/', routeServer = 'https://vrs-standing-data.adsb.lol/';
var knownRoutes = {}, knownPlanes = {}, knownPaths = {}, knownOffsets = {}, KM_PER_NM = 1.852;

function performXMLRequest(airline, number, from, to, detail, callback) {
    var requests = [], stopped = false;
    number = /\d/.test(number || '') ? String(number).trim().toUpperCase().replace(/^[A-Z]+(?=\d)|^0+(?=\d)/g, '') : '';
    var restoring = detail && !gFlightList, updating = detail && gAction === ACTION_TRACK;
    IS_TEST_MODE = true; /* Lion showed planes only over North America */

    function get(url, done, asText) {
        if (stopped) return;
        var request = new XMLHttpRequest();
        requests.push(request);
        request.onload = function () {
            if (stopped) return;
            var answer = null;
            if (request.status === 200) try { answer = asText ? request.responseText : JSON.parse(request.responseText); } catch (e) {}
            done(answer, request.status);
        };
        request.onerror = request.ontimeout = function () { if (!stopped) done(null, 0); };
        request.open('GET', url);
        request.timeout = 15000;
        request.send(null);
    }
    function finish(data) {
        if (stopped) return;
        if (data.error) stopServerAccessAnimation();
        if (!restoring) callback(data, null);
        else {
            createGlobalFlightData(data, null);
            if (!data.error && number) trackFlightWithIdx();
        }
        if (detail && !restoring && !data.error) showWholeCurve();
        if (updating && !data.error) redrawFlight();
    }
    function fail(status) { finish({ error: status === 0 ? -1 : status === 404 ? 3 : 1 }); }

    findRoutes(get, airlineCodes(airline), number, from, to, function (routes, status) {
        if (!routes) { fail(status); return; }
        if (!routes.length) { finish({ error: 3 }); return; }
        findPlanes(get, routes, function (flights, status) {
            if (!flights) { fail(status); return; }
            if (!flights.length) { finish({ error: 3 }); return; }
            var left = 2;
            function ready() { if (--left === 0) finish(describe(flights)); }
            findPaths(get, flights, ready);
            findOffsets(get, flights, ready);
        });
    });
    return { abort: function () { stopped = true; requests.forEach(function (r) { r.abort(); }); } };
}

/* Lion lists most airlines twice, with their two-letter and their three-letter code. Planes send the longer one */
function airlineRow(code) { return gAirlineCombo._data.filter(function (row) { return row[1] === code; })[0]; }
function airlineCodes(code) {
    var row = code && airlineRow(code);
    if (!row) return code ? [code] : [];
    if (code.length === 3) return [code];
    return gAirlineCombo._data.filter(function (other) { return other[2] === row[2] && /^[A-Z]{3}$/.test(other[1]); }).map(function (other) { return other[1]; });
}

function findRoutes(get, airlines, number, from, to, done) {
    var key = [airlines, number, from, to].join();
    if (knownRoutes[key]) { done(knownRoutes[key]); return; }
    function keep(routes) { knownRoutes[key] = routes; done(routes); }
    if (number && airlines.length) {
        var found = [], left = airlines.length, wrong = 404;
        airlines.forEach(function (code) {
            get(routeServer + 'routes/' + code.slice(0, 2) + '/' + code + encodeURIComponent(number) + '.json', function (route, status) {
                if (route) found.push({ callsign: route.callsign, airline: code, number: number, stops: (route._airports || []).map(function (a) {
                    return { icao: a.icao, code: a.iata || a.icao, name: a.name, lat: a.lat, lon: a.lon };
                }) });
                else if (status !== 404) wrong = status;
                if (--left) return;
                if (!found.length && wrong !== 404) { done(null, wrong); return; }
                keep(found.filter(function (r) { return r.stops.length > 1 && between(r.stops, from, to); }));
            });
        });
        return;
    }
    if (!from || !to) { done([]); return; }
    get(routeServer + 'airports.csv', function (text, status) {
        if (!text) { done(null, status); return; }
        var ends = {}, airports = {};
        text.split('\n').forEach(function (line) {
            var a = line.replace(/"([^"]*)"/g, function (all, inside) { return inside.replace(/,/g, ' '); }).split(',');
            if (!a[2]) return;
            airports[a[2]] = { icao: a[2], code: a[3] || a[2], name: a[1], lat: Number(a[6]), lon: Number(a[7]) };
            if (a[2] === from || a[3] === from) ends.from = a[2];
            if (a[2] === to || a[3] === to) ends.to = a[2];
        });
        if (!ends.from || !ends.to) { keep([]); return; }
        get(routeServer + 'routes.csv', function (list, status) {
            if (!list) { done(null, status); return; }
            var routes = [], pattern = new RegExp('^([A-Z0-9]+),[^,]*,([^,]*),([A-Z]{3}),((?:[A-Z0-9]+-)*' + ends.from + '-(?:[A-Z0-9]+-)*' + ends.to + '(?:-[A-Z0-9]+)*)\\r?$', 'gm'), line;
            while ((line = pattern.exec(list))) {
                if (airlines.length && airlines.indexOf(line[3]) < 0) continue;
                var codes = line[4].split('-'), first = codes.indexOf(ends.from), stops;
                stops = codes.slice(first, codes.indexOf(ends.to, first) + 1).map(function (code) { return airports[code]; });
                if (stops.length > 1 && stops.every(Boolean)) routes.push({ callsign: line[1], airline: line[3], number: line[2], stops: stops });
            }
            keep(routes);
        }, true);
    }, true);
}
function between(stops, from, to) {
    function at(code, start) { for (var i = start; i < stops.length; i++) if (stops[i].icao === code || stops[i].code === code) return i; return -1; }
    var first = from ? at(from, 0) : 0;
    return first >= 0 && (!to || at(to, first + 1) > 0);
}

/* An answer is good for a minute, so a click in the list asks for nothing. If the server refuses, an older one has to do */
function findPlanes(get, routes, done) {
    function known(age) { return routes.every(function (r) { var last = knownPlanes[r.callsign]; return last && Date.now() - last.time < age; }); }
    function answer() {
        var flights = [];
        routes.forEach(function (route) {
            var plane = knownPlanes[route.callsign].plane, spot = plane && (plane.lat === undefined ? plane.lastPosition : plane), flight = spot && place(route, plane, spot);
            if (flight) flights.push(flight);
        });
        done(flights);
    }
    var groups = [], left, wrong = null;
    if (known(60000)) { answer(); return; }
    for (var i = 0; i < routes.length; i += 100) groups.push(routes.slice(i, i + 100));
    left = groups.length;
    groups.forEach(function (group) {
        get(planeServer + 'v2/callsign/' + group.map(function (r) { return encodeURIComponent(r.callsign); }).join(','), function (data, status) {
            if (!data || !data.ac) wrong = status;
            else {
                group.forEach(function (r) { knownPlanes[r.callsign] = { time: Date.now(), plane: null }; });
                data.ac.forEach(function (plane) { var last = knownPlanes[(plane.flight || '').trim()]; if (last) last.plane = plane; });
            }
            if (--left) return;
            if (wrong === null || known(900000)) answer(); else done(null, wrong);
        });
    });
}
/* The leg that a plane is on: the one that it is least far away from. Routes come from volunteers, so one that does not fit is left out */
function place(route, plane, spot) {
    var here = { lat: spot.lat, lon: spot.lon }, best = null, grounded = plane.alt_baro === 'ground';
    for (var i = 0; i + 1 < route.stops.length; i++) {
        var from = route.stops[i], to = route.stops[i + 1], ahead = distance(here, to), detour = distance(from, here) + ahead - distance(from, to);
        var away = !grounded && ahead > 100 && plane.track !== undefined && Math.abs(((plane.track - bearing(here, to)) % 360 + 540) % 360 - 180) < 70;
        if (!best || detour + (away ? 1000 : 0) < best.cost) best = { cost: detour + (away ? 1000 : 0), leg: i, detour: detour, ahead: ahead, whole: distance(from, to) };
    }
    if (best.detour > Math.max(300, best.whole * 0.5)) return null;
    if (grounded && best.ahead > 15) return null;
    return { route: route, plane: plane, here: here, leg: best.leg, ahead: best.ahead, landed: grounded, departed: null, arrived: null };
}
function radians(degrees) { return degrees * Math.PI / 180; }
function distance(a, b) {
    var x = Math.sin(radians(b.lat - a.lat) / 2), y = Math.sin(radians(b.lon - a.lon) / 2);
    return 12742 * Math.asin(Math.min(1, Math.sqrt(x * x + Math.cos(radians(a.lat)) * Math.cos(radians(b.lat)) * y * y)));
}
function bearing(a, b) {
    var turn = radians(b.lon - a.lon), up = radians(a.lat), end = radians(b.lat);
    return Math.atan2(Math.sin(turn) * Math.cos(end), Math.cos(up) * Math.sin(end) - Math.sin(up) * Math.cos(end) * Math.cos(turn)) * 180 / Math.PI;
}

/* The server refuses more than a few requests in a row, so the other flights get theirs next time and an estimate until then */
function findPaths(get, flights, done) {
    var wanted = flights.filter(function (f) {
        f.key = f.plane.hex + f.route.callsign + f.leg;
        var known = knownPaths[f.key];
        if (known) { f.departed = known.departed; f.arrived = known.arrived; }
        return !known || (f.landed && !known.arrived);
    }).slice(0, 5);
    function next() {
        var flight = wanted.shift();
        if (!flight) { done(); return; }
        get(planeServer + '1/trace/full/' + flight.plane.hex, function (path) {
            if (!path || !path.trace) { done(); return; }
            knownPaths[flight.key] = readPath(flight, path);
            next();
        });
    }
    next();
}
/* Goes back from the newest point to the landing, if there was one, and on to the take-off */
function readPath(flight, path) {
    var points = path.trace, from = flight.route.stops[flight.leg], i = points.length - 1;
    function down(n) { return points[n][3] === 'ground'; }
    function time(n) { return (path.timestamp + points[n][0]) * 1000; }
    if (flight.landed) {
        while (i > 0 && down(i)) i--;
        if (i > 0 && i < points.length - 1) flight.arrived = time(i + 1);
    }
    while (i > 0 && !down(i - 1) && !(points[i][6] & 2)) i--;
    if (distance(from, { lat: points[i][1], lon: points[i][2] }) < 40) flight.departed = time(i);
    return { departed: flight.departed, arrived: flight.arrived };
}

function findOffsets(get, flights, done) {
    var places = {}, list;
    flights.forEach(function (f) { f.route.stops.forEach(function (stop) { if (knownOffsets[stop.icao] === undefined) places[stop.icao] = stop; }); });
    list = Object.keys(places).map(function (code) { return places[code]; });
    if (!list.length) { done(); return; }
    function all(name) { return list.map(function (stop) { return stop[name].toFixed(2); }).join(); }
    get('https://api.open-meteo.com/v1/forecast?timezone=auto&latitude=' + all('lat') + '&longitude=' + all('lon'), function (answer) {
        if (answer) [].concat(answer).forEach(function (at, i) { knownOffsets[list[i].icao] = at.utc_offset_seconds / 60; });
        done();
    });
}

function describe(flights) {
    var data = { flights: [], airports: {}, error: 0 };
    flights.forEach(function (flight) {
        var plane = flight.plane, stops = flight.route.stops, name = airlineRow(flight.route.airline);
        stops.forEach(function (stop) {
            data.airports[stop.code] = { name: stop.name, latitude: Math.abs(stop.lat) + (stop.lat < 0 ? 'S' : 'N'), longitude: Math.abs(stop.lon) + (stop.lon < 0 ? 'W' : 'E') };
        });
        var speed = plane.gs || 0, landing = flight.landed ? flight.arrived : Date.now() + minutes(flight.ahead, speed, flight.ahead > 300 ? 420 : 300, 10) * 60000;
        var start = flight.departed || (flight.landed ? null : Date.now() - minutes(distance(stops[flight.leg], flight.here), speed, 420, 6) * 60000);
        data.flights.push({ number: flight.route.number, airlineCode: flight.route.airline, airlineName: name ? name[2] : flight.route.airline, legs: stops.slice(1).map(function (stop, i) {
            var now = i === flight.leg;
            return {
                status: i < flight.leg || (now && flight.landed) ? 'Landed' : now ? 'Enroute' : 'Scheduled',
                duration: null,
                depart: moment(stops[i], now ? start : null),
                arrive: moment(stop, now ? landing : null),
                tracking: { heading: plane.track === undefined ? null : plane.track, speed: Math.round(speed * 1.15078), altitude: flight.landed ? 0 : plane.alt_baro || plane.alt_geom || null,
                            latitude: Math.abs(flight.here.lat) + (flight.here.lat < 0 ? 'S' : 'N'), longitude: Math.abs(flight.here.lon) + (flight.here.lon < 0 ? 'W' : 'E'), timeLeft: null }
            };
        }) });
    });
    return data;
}
/* Compared with real flights, mostly right to within ten minutes */
function minutes(km, speed, least, more) { return km * 1.05 / KM_PER_NM / Math.max(speed, least) * 60 + more; }
function moment(stop, time) {
    var text = time ? stamp(time, knownOffsets[stop.icao]) : 'N/A';
    return { scheduled: text, estimated: text, actual: text, best: text, airportCode: stop.code, gate: 'N/A', terminal: 'N/A' };
}
function stamp(time, offset) {
    if (offset === undefined) offset = -new Date(time).getTimezoneOffset();
    function two(n) { return (n < 10 ? '0' : '') + n; }
    var size = Math.abs(offset);
    return new Date(time + offset * 60000).toISOString().slice(0, 19) + (offset < 0 ? '-' : '+') + two(Math.floor(size / 60)) + ':' + two(size % 60);
}

/* Lion fetched a new position every five minutes, but drew it only after a click on the map */
function redrawFlight() {
    if (gMode !== MODE_TRACK || !gFlightStatus || !(gMap.__canvas.getAttribute('zoomState') > ZOOMING)) return;
    var context = gMap.__ctx;
    context.save();
    context.drawImageFromRect(gColorMap, gMap.__left, gMap.__top, gMap.__width, gMap.__hght, 0, 0, VIEW_WIDTH, VIEW_HGHT, 'copy');
    Util.drawRect(context, 0, 0, VIEW_WIDTH, VIEW_HGHT, 'rgba(82, 82, 82, .5)', true);
    drawFlightPath(new AppleRect(gMap.__left, gMap.__top, gMap.__left + gMap.__width, gMap.__top + gMap.__hght), true);
    context.restore();
    createFlightStatus(gFlightStatus.leg.legNumber + 1);
}
/* The curve of a long flight, and the plane on it, would be behind the yellow bar */
function showWholeCurve() {
    gDepartLoc.forEach(function (from, i) {
        var to = gArriveLoc[i];
        growHghtToIncludePt({ x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 - Math.abs(to.x - from.x) / 4 });
    });
    var wide = gPtRect.x2 - gPtRect.x1, high = gPtRect.y2 - gPtRect.y1;
    if (high > wide * 0.4 && high < wide * 0.68) gPtRect.y1 = gPtRect.y2 - wide * 0.68;
}

window.addEventListener('load', function () {
    /* Slips of the widget itself: it looked for a code in a list with another order, and Track stayed grey after a click on a city */
    comboBox.prototype.setSelectedCode = function (code) {
        for (var i = 0; i < this._data.length; i++) if (this._data[i][1] === code) { this.setSelectedIndex(i); return; }
    };
    function chosen() {
        if (gMode !== MODE_START || gSearchTimer) return;
        gAirline = gAirlineCombo.getSelectedCode();
        gDepartCity = gDepartCombo.getSelectedCode();
        gArriveCity = gArriveCombo.getSelectedCode();
        updateActionButtonEnabled();
    }
    ['keyup', 'click'].forEach(function (kind) { document.addEventListener(kind, function () { setTimeout(chosen, 500); }, true); });

    backsideLogoClicked = clickOnProvider = function () { widget.openURL('https://www.adsb.lol'); };

    /* Lion wrote the terminal and the gate there */
    var lions = createFlightStatus;
    createFlightStatus = function (legs) {
        lions(legs);
        if (gFlightStatus.status === 'Landed')
            Util.$('flightStatus').lastChild.innerText = Util.getLocalizedString('Flight Landed') + ' ' + formatDateForDisplay(getBestDateFromInfo(gFlightStatus.leg.arrive), true);
    };
}, true);
