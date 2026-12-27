(function () {
    var n = window.__dashboard, held = [], regions = [];

    function Menu() { this.items = []; }
    Menu.prototype = {
        addMenuItem: function (title) { this.items.push({ title: String(title), enabled: true, tag: 0 }); },
        addSeparatorMenuItem: function () { this.items.push({ separator: true, tag: 0 }); },
        setMenuItemEnabledAtIndex: function (i, on) { this.items[i].enabled = !!on; },
        setMenuItemTagAtIndex: function (i, tag) { this.items[i].tag = tag; },
        getMenuItemTagAtIndex: function (i) { return this.items[i] ? this.items[i].tag : -1; },
        popup: function (x, y) { return n.popup(JSON.stringify(this.items), Number(x), Number(y)); }
    };

    var calculator = {
        evaluateExpression: function (text, digits) {
            if (text === 'decimal_string') return n.separator('decimal');
            if (text === 'thousands_separator') return n.separator('thousands');
            if (!/^[-+*\/().0-9eE\s]*$/.test(text)) return 'NAN';
            var value;
            try { value = (0, eval)('(' + text.replace(/([-+*\/])\s*-/g, '$1 -') + ')'); } catch (e) { return 'NAN'; }
            if (typeof value !== 'number' || isNaN(value)) return /\/\s*-?0*\.?0*\s*$/.test(text) ? 'DIVBYZERO' : 'NAN';
            if (!isFinite(value)) return text.indexOf('/') >= 0 ? 'DIVBYZERO' : 'INFINITY';
            return String(Number(value.toPrecision(Math.min(digits || 16, 15))));
        }
    };

    window.widget = {
        identifier: n.identifier(),
        calculator: calculator,
        startupRequest: null,
        preferenceForKey: function (key) {
            var text = n.preference(String(key));
            return text ? JSON.parse(text).value : undefined;
        },
        setPreferenceForKey: function (value, key) {
            n.setPreference(String(key), value === null || value === undefined ? '' : JSON.stringify({ value: value }));
        },
        openURL: function (url) { n.openURL(String(url)); },
        openApplication: function (id) { n.openApplication(String(id)); },
        prepareForTransition: function (to) { n.prepareTransition(String(to)); },
        performTransition: function () { n.performTransition(); },
        setCloseBoxOffset: function (x, y) { n.closeBox(Number(x), Number(y)); },
        setPositionOffset: function (x, y) { n.positionOffset(Number(x), Number(y)); },
        resizeAndMoveTo: function (x, y, w, h) { n.resize(Number(x), Number(y), Number(w), Number(h)); },
        createMenu: function () { return new Menu(); },
        usesMetricUnits: function () { return n.metric() == 1; },
        closestCity: function () { return n.closestCity(); },
        system: function (command, done) {
            var result = { outputString: null, errorString: null, status: 0, onreadoutput: null, onreaderror: null };
            result.write = result.close = result.cancel = function () {};
            if (!done) {
                var answer = JSON.parse(n.system(String(command)));
                result.outputString = answer.output; result.errorString = answer.error; result.status = answer.status;
                return result;
            }
            var ticket = held.push(function (text) {
                var answer = JSON.parse(text);
                result.outputString = answer.output; result.errorString = answer.error; result.status = answer.status;
                if (answer.output && result.onreadoutput) result.onreadoutput(answer.output);
                if (answer.error && result.onreaderror) result.onreaderror(answer.error);
                done(result);
            }) - 1;
            n.systemLater(String(command), ticket);
            return result;
        }
    };

    window.__dashboardFinished = function (ticket, text) { var f = held[ticket]; held[ticket] = null; if (f) f(text); };
    /* Lion's clock never stops its second hand, so repeating timers rest while the Dashboard is closed. Quick ones are taken
       away; slow ones, like the one for the weather, go on and make up for a missed call when it opens.
       A timer that comes back has a new number, so resting holds them by the number that the widget knows. */
    var closed = false, shown = false, repeat = window.setInterval, unrepeat = window.clearInterval, unlater = window.clearTimeout;
    var resting = {}, MINUTE = 60000;
    function start(work, delay) {
        var timer = { delay: Number(delay) || 0, missed: false };
        timer.work = function () { if (closed) timer.missed = true; else work(); };
        var id = timer.now = repeat.call(window, timer.work, delay);
        resting[id] = timer;
        if (closed && timer.delay < MINUTE) rest(timer);
        return id;
    }
    function rest(timer) { unrepeat.call(window, timer.now); timer.now = 0; }
    function setClosed(now) {
        if (closed === now) return;
        closed = now;
        Object.keys(resting).forEach(function (id) {
            var timer = resting[id];
            if (!timer) return;
            if (closed) { if (timer.delay < MINUTE) rest(timer); return; }
            if (!timer.now) timer.now = repeat.call(window, timer.work, timer.delay);
            else if (timer.missed) { timer.missed = false; setTimeout(function () { if (resting[id] === timer) timer.work(); }, 0); }
        });
    }
    /* Animations run on every refresh of the screen. Apple's all go by the clock: AppleAnimator, and what repeats every 13 ms.
       Only the hands of World Clock take fixed steps, so those are fitted to the time that has passed.
       The timer goes on underneath and takes over if no refresh comes. */
    var moving = {}, running = false, lastFrame = 0;
    function run(work, extra) { if (typeof work === 'function') work.apply(window, extra); else (0, eval)(String(work)); }
    function spin(work, delay) {
        var last = Date.now() - delay;
        return function () {
            var now = Date.now(), hands = window.spinHandsAnimation, least = hands.incrementMin, most = hands.incrementMax, part = Math.min(now - last, 50) / delay;
            last = now;
            hands.incrementMin = least * part; hands.incrementMax = most * part;
            run(work);
            if (hands.incrementMin === least * part) hands.incrementMin = least;
            if (hands.incrementMax === most * part) hands.incrementMax = most;
        };
    }
    function frames() { if (!running) { running = true; n.frames(); } }
    window.__dashboardFrame = function () {
        lastFrame = Date.now();
        if (!closed) Object.keys(moving).forEach(function (id) {
            if (moving[id]) try { moving[id](); } catch (e) { n.note(String(e)); }
        });
        running = !closed && Object.keys(moving).length > 0;
        return running;
    };
    window.setInterval = function (work, delay) {
        var extra = Array.prototype.slice.call(arguments, 2), code = String(work), id;
        var spins = /^animateHandSpin\(\)/.test(code);
        if (delay != 13 && !spins && !/^animate\(clockFaceAnimation\)/.test(code) && !(extra[0] && extra[0].animate === work))
            return start(function () { run(work, extra); }, delay);
        var step = spins ? spin(work, delay) : function () { run(work, extra); };
        id = start(function () {
            frames();
            if (Date.now() - lastFrame > 50) step();
        }, delay);
        moving[id] = step;
        lastFrame = Date.now();
        frames();
        return id;
    };
    window.clearInterval = window.clearTimeout = function (id) {
        var timer = resting[id];
        delete moving[id];
        delete resting[id];
        unlater.call(window, timer ? timer.now : id);
    };
    window.__dashboardCall = function (name) {
        if (name === 'onshow') setClosed(false);
        if (name === 'onhide') setTimeout(function () { setClosed(!shown); }, 0);
        shown = name === 'onshow' || (shown && name !== 'onhide');
        var f = window.widget[name];
        if (typeof f === 'string') f = new Function(f);
        if (typeof f === 'function') f.call(window.widget);
        var event = document.createEvent('Event');
        event.initEvent({ onshow: 'widgetshow', onhide: 'widgethide', onremove: 'widgetremove' }[name] || name, false, false);
        document.dispatchEvent(event);
    };

    /* Calls that the web engine has dropped since 2011 */
    var context = CanvasRenderingContext2D.prototype;
    function define(name, f) { if (!context[name]) context[name] = f; }
    define('setAlpha', function (a) { this.globalAlpha = a; });
    define('setCompositeOperation', function (o) { this.globalCompositeOperation = o; });
    define('setLineWidth', function (w) { this.lineWidth = w; });
    define('setLineCap', function (c) { this.lineCap = c; });
    define('setLineJoin', function (j) { this.lineJoin = j; });
    function colour(property) {
        return function (a, b, c, d) {
            var part = function (v) { return Math.round(v * 255); };
            if (typeof a === 'string') this[property] = a;
            else if (arguments.length <= 2) this[property] = 'rgba(' + [part(a), part(a), part(a), b === undefined ? 1 : b] + ')';
            else this[property] = 'rgba(' + [part(a), part(b), part(c), d === undefined ? 1 : d] + ')';
        };
    }
    define('setFillColor', colour('fillStyle'));
    define('setStrokeColor', colour('strokeStyle'));
    define('drawImageFromRect', function (image, sx, sy, sw, sh, dx, dy, dw, dh, operation) {
        var before = this.globalCompositeOperation;
        if (operation) this.globalCompositeOperation = operation;
        this.drawImage(image, sx, sy, sw, sh, dx, dy, dw, dh);
        this.globalCompositeOperation = before;
    });
    define('clearShadow', function () { this.shadowColor = 'transparent'; this.shadowBlur = this.shadowOffsetX = this.shadowOffsetY = 0; });
    define('setShadow', function (x, y, blur, c) { this.shadowOffsetX = x; this.shadowOffsetY = y; this.shadowBlur = blur; this.shadowColor = typeof c === 'string' ? c : 'rgba(0,0,0,0.5)'; });

    /* An onclick looks for a function in the element first, and in 2011 an element had none of these. Tile Game's own click() was never found */
    var click = HTMLElement.prototype.click;
    [HTMLElement, Element, Document, DocumentFragment, CharacterData].forEach(function (kind) {
        ['click', 'animate', 'remove', 'append', 'prepend', 'before', 'after', 'closest', 'replaceWith', 'scroll'].forEach(function (name) { delete kind.prototype[name]; });
    });
    HTMLInputElement.prototype.click = HTMLButtonElement.prototype.click = click;

    /* WebKit puts the cursor where a selected text is clicked, also if the widget selected it only during that click */
    var selected = null, select = HTMLInputElement.prototype.select;
    HTMLInputElement.prototype.select = function () { selected = this; select.call(this); };
    window.addEventListener('mousedown', function () { selected = null; }, true);
    window.addEventListener('click', function () {
        setTimeout(function () { if (selected && selected === document.activeElement) select.call(selected); }, 0);
    }, true);

    /* Dates took the name of a style */
    var styles = { toLocaleTimeString: { short: { hour: 'numeric', minute: '2-digit' } },
                   toLocaleDateString: { short: { year: '2-digit', month: 'numeric', day: 'numeric' }, medium: { year: 'numeric', month: 'short', day: 'numeric' }, long: { year: 'numeric', month: 'long', day: 'numeric' } } };
    Object.keys(styles).forEach(function (name) {
        var real = Date.prototype[name];
        Date.prototype[name] = function (style) { return styles[name][style] ? real.call(this, [], styles[name][style]) : real.apply(this, arguments); };
    });

    /* Style that only old WebKit knew: -khtml-* gets its new name, -apple-dashboard-region tells where a widget is not dragged by, and a font may have a stray word at its end */
    function rules(text) {
        var found = [], pattern = /([^{}]+)\{([^{}]*)\}/g, match;
        text = text.replace(/\/\*[\s\S]*?\*\//g, '');
        while ((match = pattern.exec(text))) {
            var selector = match[1].trim();
            if (selector.charAt(0) === '@' || !/-khtml-|-apple-dashboard-region|" (bold|normal|italic)/.test(match[2])) continue;
            match[2].split(';').forEach(function (declaration) {
                var region = /-apple-dashboard-region\s*:\s*(.*)/.exec(declaration), font = /^\s*font\s*:(.*") (bold|normal|italic)\s*$/.exec(declaration);
                if (font) found.push(selector + '{font:' + font[1] + '}');
                if (region) { if (/control/.test(region[1])) regions.push(selector); }
                else if (/^\s*-khtml-/.test(declaration)) found.push(selector + '{' + declaration.replace('-khtml-', '-webkit-') + '}');
            });
        }
        return found.join('\n');
    }
    window.__dashboardLoaded = function () {
        var added = 'html{-webkit-user-select:none} body{cursor:default}\n';
        Array.prototype.forEach.call(document.styleSheets, function (sheet) {
            var owner = sheet.ownerNode, text = '';
            if (sheet.href) {
                try { var r = new XMLHttpRequest(); r.open('GET', sheet.href, false); r.send(null); text = r.responseText; } catch (e) {}
            } else if (owner) text = owner.textContent;
            text.replace(/@import\s+(?:url\()?["']?([^"')]+)["']?\)?/g, function (all, href) {
                try { var r = new XMLHttpRequest(); r.open('GET', new URL(href, sheet.href || document.baseURI).href, false); r.send(null); added += rules(r.responseText); } catch (e) {}
            });
            added += rules(text) + '\n';
        });
        var style = document.createElement('style');
        style.textContent = added;
        var head = document.head || document.documentElement;
        head.insertBefore(style, head.firstChild);
    };
    if (n.manages() == 1) {
        window.widgetManager = {
            getWidgets: function () { return JSON.parse(n.widgetList()); },
            enableWidget: function (id, on) { n.enableWidget(String(id), !!on); },
            open: function (id) { n.openWidget(String(id)); },
            close: function () { n.closeManager(); },
            deleteWidget: function (id) { n.deleteWidget(String(id)); }
        };
        window.__dashboardDeleted = function (id, done) { if (widgetManager.ondeletewidget) widgetManager.ondeletewidget(id, done); };
    }
    window.__dashboardIsControl = function (x, y) {
        for (var e = document.elementFromPoint(x, y); e && e.nodeType === 1; e = e.parentNode) {
            if (/^(INPUT|SELECT|TEXTAREA|BUTTON|A|EMBED|OBJECT|OPTION)$/.test(e.tagName) || e.isContentEditable) return true;
            if (/control/.test(e.getAttribute('style') || '') && /-apple-dashboard-region/.test(e.getAttribute('style'))) return true;
            for (var i = 0; i < regions.length; i++) { try { if (e.matches(regions[i])) return true; } catch (error) {} }
        }
        return false;
    };
    /* WebKit would push a widget off the menu bar and the Dock */
    window.resizeTo = function (w, h) { n.resize(window.screenX, window.screenY, Number(w), Number(h)); };
    window.resizeBy = function (w, h) { n.resize(window.screenX, window.screenY, window.outerWidth + Number(w), window.outerHeight + Number(h)); };
    window.moveTo = function (x, y) { n.resize(Number(x), Number(y), window.outerWidth, window.outerHeight); };
    window.moveBy = function (x, y) { n.resize(window.screenX + Number(x), window.screenY + Number(y), window.outerWidth, window.outerHeight); };
    /* Search fields sent a search event for Return, for the clear button and, if incremental, after a pause in typing */
    var searchTimer = null, realSearch = false;
    function searchField(e) { return e.target && e.target.tagName === 'INPUT' && e.target.getAttribute('type') === 'search' && !realSearch; }
    function search(field) {
        clearTimeout(searchTimer);
        var event = document.createEvent('Event'), code = field.getAttribute('onsearch');
        event.initEvent('search', true, true);
        if (code && !('onsearch' in field)) new Function('event', code).call(field, event);
        field.dispatchEvent(event);
    }
    document.addEventListener('search', function (e) { if (e.isTrusted) realSearch = true; }, true);
    document.addEventListener('keypress', function (e) { if ((e.keyCode === 13 || e.keyCode === 3) && searchField(e)) setTimeout(function () { search(e.target); }, 0); });
    document.addEventListener('input', function (e) {
        if (!searchField(e)) return;
        clearTimeout(searchTimer);
        if (!e.target.value) search(e.target);
        else if (e.target.hasAttribute('incremental')) searchTimer = setTimeout(function () { search(e.target); }, 400);
    });
    window.addEventListener('load', function () { setTimeout(function () { n.pageLoaded(); }, 0); });
    window.onerror = function (message, url, line) { n.note(message + ' (' + String(url).split('/').pop() + ':' + line + ')'); };
})();
