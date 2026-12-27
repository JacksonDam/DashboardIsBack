/* Weather from open-meteo.com, in the shape that Lion's Weather widget expects */
var timerInterval = 900000;

function weatherKind(code, day) {
    if (code === 0) return ['Clear', day ? 'sun' : 'moon'];
    if (code === 1) return ['Mostly Clear', day ? 'partlycloudy' : ['moon', 'partlycomboclouds']];
    if (code === 2) return ['Partly Cloudy', day ? 'partlycloudy' : ['moon', 'partlycomboclouds']];
    if (code === 3) return ['Cloudy', 'clouds'];
    if (code === 45 || code === 48) return ['Fog', 'fog'];
    if (code >= 51 && code <= 55) return ['Drizzle', 'rain&clouds'];
    if (code === 56 || code === 57 || code === 66 || code === 67) return ['Freezing Rain', 'rain&snow'];
    if (code >= 61 && code <= 63) return ['Rain', 'rain&clouds'];
    if (code === 65) return ['Heavy Rain', 'rain'];
    if (code === 77) return ['Flurries', 'flurries'];
    if (code >= 71 && code <= 86 && !(code >= 80 && code <= 82)) return ['Snow', 'snow'];
    if (code >= 80 && code <= 82) return ['Showers', day ? 'rain&sun' : 'rain'];
    return ['Thunderstorms', 'lightening'];
}
function weatherGet(url, done) {
    var request = new XMLHttpRequest();
    request.onload = function () { var data = null; try { data = JSON.parse(request.responseText); } catch (e) {} done(data); };
    request.onerror = function () { done(null); };
    request.open('GET', url);
    request.send(null);
    return request;
}
function weatherError(text) { return { error: true, errorString: text }; }
function moonPhase(time) {
    var age = ((time / 86400000 - 10962.76) % 29.530589 + 29.530589) % 29.530589;
    return Math.round(age / 29.530589 * 24) % 24 + 1;
}
function placeFor(zip) {
    var parts = String(zip).split('~');
    if (parts.length === 3) return { latitude: parts[0], longitude: parts[1], city: parts[2] };
    for (var name in window.zipcodes || {}) {
        var known = zipcodes[name];
        if (known.postal === zip || known.postal.split('|')[0] === zip) return { search: name, state: known.state, country: known.country };
    }
    return { search: String(zip) };
}
function findPlaces(text, done) {
    var name = String(text).split(',')[0].trim();
    return weatherGet('https://geocoding-api.open-meteo.com/v1/search?count=10&language=en&format=json&name=' + encodeURIComponent(name), function (data) {
        done(data ? data.results || [] : null);
    });
}
function fetchWeatherData(callback, zip) {
    var place = placeFor(zip);
    if (place.latitude) return fetchForecast(callback, place);
    return findPlaces(place.search, function (places) {
        if (!places || !places.length) { callback(weatherError('place not found')); return; }
        var best = places[0];
        if (place.country) places.some(function (p) {
            var same = place.country === 'US' ? p.country_code === 'US' : p.country === place.country;
            if (same) best = p;
            return same;
        });
        fetchForecast(callback, { latitude: best.latitude, longitude: best.longitude, city: best.name });
    });
}
function fetchForecast(callback, place) {
    return weatherGet('https://api.open-meteo.com/v1/forecast?latitude=' + place.latitude + '&longitude=' + place.longitude +
        '&current=temperature_2m,weather_code,is_day&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset&temperature_unit=fahrenheit&timezone=auto&forecast_days=6', function (data) {
        if (!data || !data.current || !data.daily) { callback(weatherError('no forecast')); return; }
        var days = ['SUN', 'MON', 'TUES', 'WED', 'THU', 'FRI', 'SAT'], daily = data.daily, clock = function (t) { return t.split('T')[1]; };
        var now = weatherKind(data.current.weather_code, data.current.is_day);
        callback({
            error: false, errorString: null, city: place.city, link: 'https://open-meteo.com/',
            time: clock(data.current.time), sunrise: clock(daily.sunrise[0]), sunset: clock(daily.sunset[0]), phase: moonPhase(Date.now()),
            temp: Math.round(data.current.temperature_2m), description: now[0], icon: data.current.weather_code, icons: now[1],
            hi: Math.round(daily.temperature_2m_max[0]), lo: Math.round(daily.temperature_2m_min[0]),
            forecast: daily.time.map(function (day, i) {
                var kind = weatherKind(daily.weather_code[i], true), parts = day.split('-');
                return { hi: Math.round(daily.temperature_2m_max[i]), lo: Math.round(daily.temperature_2m_min[i]), icon: daily.weather_code[i], ouricon: kind[1],
                         description: kind[0], daycode: days[new Date(parts[0], parts[1] - 1, parts[2]).getDay()] };
            })
        });
    });
}
function validateWeatherLocation(location, callback) {
    return findPlaces(location, function (places) {
        if (!places) { callback(weatherError('no answer')); return; }
        callback({ error: false, errorString: null, refine: false, cities: places.map(function (p) {
            var state = p.country_code === 'US' ? p.admin1 : p.admin1 && p.admin1 !== p.name ? p.admin1 + ' (' + p.country + ')' : p.country || '';
            return { name: p.name, state: state, zip: [p.latitude, p.longitude, p.name].join('~') };
        }) });
    });
}
