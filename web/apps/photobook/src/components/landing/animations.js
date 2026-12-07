export function initializeLandingAnimations(root, bookScenes) {
    [
        [".bookstage", bookScenes.hero],
        [".book3", bookScenes.steps],
        [".offer .spread", bookScenes.spread1],
    ].forEach(([selector, markup]) => {
        root.querySelector(selector).innerHTML = markup;
    });
    let active = true;
    const controller = new AbortController();
    const frames = new Set();
    const timers = new Set();
    const intervals = new Set();
    const observers = [];
    const motion = { ZF: 1, foldQuiet: 0, storyAtStart: false };
    const bookTimingScale = matchMedia("(max-width: 900px)").matches ? 0.75 : 1;
    const html = document.documentElement;
    const body = document.body;
    const scrollBehavior = html.getAttribute("data-scroll-behavior");
    html.setAttribute("data-scroll-behavior", "smooth");
    const htmlClasses = ["anim", "mobile-hero", "rv-js", "jon"].map((name) => [
        name,
        html.classList.contains(name),
    ]);
    const bodyClasses = ["splashed", "greened"].map((name) => [
        name,
        body.classList.contains(name),
    ]);
    const zoom = html.style.zoom;
    const zoomFactor = html.style.getPropertyValue("--zf");
    const attributes = Array.from(root.querySelectorAll("*")).map((element) => [
        element,
        ["class", "style", "open"].map((name) => [
            name,
            element.getAttribute(name),
        ]),
    ]);

    function listen(target, type, listener, options) {
        target.addEventListener(type, listener, {
            ...(typeof options === "boolean" ? { capture: options } : options),
            signal: controller.signal,
        });
    }

    function requestAnimationFrame(callback) {
        if (!active) return 0;
        const id = window.requestAnimationFrame((time) => {
            frames.delete(id);
            if (active) callback(time);
        });
        frames.add(id);
        return id;
    }

    function cancelAnimationFrame(id) {
        frames.delete(id);
        window.cancelAnimationFrame(id);
    }

    function setTimeout(callback, delay) {
        if (!active) return 0;
        const id = window.setTimeout(() => {
            timers.delete(id);
            if (active) callback();
        }, delay);
        timers.add(id);
        return id;
    }

    function clearTimeout(id) {
        timers.delete(id);
        window.clearTimeout(id);
    }

    function setInterval(callback, delay) {
        const id = window.setInterval(() => {
            if (active) callback();
        }, delay);
        intervals.add(id);
        return id;
    }

    class IntersectionObserver extends window.IntersectionObserver {
        constructor(callback, options) {
            super((...args) => {
                if (active) callback(...args);
            }, options);
            observers.push(this);
        }
    }

    class ResizeObserver extends window.ResizeObserver {
        constructor(callback) {
            super((...args) => {
                if (active) callback(...args);
            });
            observers.push(this);
        }
    }

    class MutationObserver extends window.MutationObserver {
        constructor(callback) {
            super((...args) => {
                if (active) callback(...args);
            });
            observers.push(this);
        }
    }
    if (!matchMedia("(prefers-reduced-motion: reduce)").matches)
        html.classList.add(
            matchMedia("(min-width: 901px)").matches ? "anim" : "mobile-hero",
        );
    (function () {
        var d = document.documentElement,
            r0 = devicePixelRatio || 1,
            ok = false;
        try {
            if (CSS.supports("zoom", "2")) {
                var c = document.createElement("div"),
                    k = document.createElement("div");
                c.style.cssText =
                    "position:absolute;visibility:hidden;width:400px;container-type:inline-size;zoom:2";
                k.style.cssText = "width:50cqw";
                c.appendChild(k);
                d.appendChild(c);
                ok = k.offsetWidth === 200;
                c.remove();
            }
        } catch {
            ok = false;
        }
        function z() {
            var q = (devicePixelRatio || 1) / r0,
                f = ok
                    ? Math.max(
                          1,
                          Math.min(
                              (innerWidth * q) / 1728,
                              (innerHeight * q) / 900,
                          ),
                      )
                    : 1;
            d.style.zoom = f > 1 ? f : "";
            d.style.setProperty("--zf", f);
            motion.ZF = f;
        }
        z();
        listen(window, "resize", z);
    })();
    var BEND = 22;
    function paperLeaf(host, front, back, n) {
        var h = "",
            end = "",
            NS = n || 6;
        for (var k = 0; k < NS; k++) {
            var lf = "left:calc((100% - 3px) * " + -k + " + 1px)",
                lb = "left:calc((100% - 3px) * " + -(NS - 1 - k) + " + 2px)",
                cut = k ? "calc(100% / " + NS + " * " + k + " + .5px)" : "0px";
            h +=
                '<div class="sk"><div class="sf"><i class="pa" style="' +
                lf +
                ";clip-path:inset(0 0 0 " +
                cut +
                ')"></i><div class="pp f" style="' +
                lf +
                '">' +
                front +
                '</div><i class="sh"></i></div>' +
                '<div class="sb"><i class="pa" style="' +
                lb +
                ";clip-path:inset(0 " +
                cut +
                ' 0 0)"></i><div class="pp b" style="' +
                lb +
                '">' +
                back +
                '</div><i class="sh"></i></div>';
            end += "</div>";
        }
        host.innerHTML = h + end;
        return [].slice.call(host.querySelectorAll(".sk"));
    }
    function bendTurn(strips, from, to, D, E, P, B) {
        var K = 30,
            dir = to > from ? 1 : -1,
            last,
            NS = strips.length;
        B = B || BEND;
        function bend(p) {
            if (p < 0.5) return Math.sin(2 * Math.PI * p);
            if (p < 0.82) {
                var s = Math.sin((Math.PI * (p - 0.5)) / 0.32);
                return -0.6 * s * s;
            }
            return 0;
        }
        function at(p, k) {
            var d = (dir * B * bend(p)) / NS;
            return {
                th: from + (to - from) * p,
                d: d,
                phi: from + (to - from) * p + (k + 1) * d,
            };
        }
        strips.forEach(function (s, k) {
            var tf = [],
                sf = [],
                sb = [];
            for (var i = 0; i <= K; i++) {
                var p = i / K,
                    a = at(p, k);
                tf.push({
                    offset: p,
                    transform: k
                        ? "rotateY(" + a.d.toFixed(3) + "deg)"
                        : P +
                          "rotateY(" +
                          (a.th + a.d).toFixed(3) +
                          "deg) translateZ(" +
                          (((2 * B) / BEND) * Math.sin(Math.PI * p)).toFixed(
                              2,
                          ) +
                          "px)",
                });
                sf.push({
                    offset: p,
                    opacity: Math.min(1, Math.max(0, -a.phi / 90)),
                });
                sb.push({
                    offset: p,
                    opacity: Math.min(1, Math.max(0, (180 + a.phi) / 90)),
                });
            }
            var c = 0.5;
            for (var j = 1; j <= 400; j++) {
                var q0 = at((j - 1) / 400, k).phi + 90,
                    q1 = at(j / 400, k).phi + 90;
                if (q0 * q1 <= 0) {
                    c = (j - 1 + q0 / (q0 - q1)) / 400;
                    break;
                }
            }
            var frontFirst = from > -90,
                show = [
                    { visibility: "visible" },
                    { visibility: "visible", offset: c },
                    { visibility: "hidden", offset: c },
                    { visibility: "hidden" },
                ],
                hide = [
                    { visibility: "hidden" },
                    { visibility: "hidden", offset: c },
                    { visibility: "visible", offset: c },
                    { visibility: "visible" },
                ];
            var o = { duration: D, easing: E, fill: "forwards" },
                f = s.children[0],
                b = s.children[1];
            f.animate(frontFirst ? show : hide, o);
            b.animate(frontFirst ? hide : show, o);
            f.lastElementChild.animate(sf, o);
            b.lastElementChild.animate(sb, o);
            last = s.animate(tf, o);
        });
        return last.finished.catch((error) => {
            if (active) throw error;
        });
    }
    (function () {
        var sec = root.querySelector(".steps");
        if (!sec) return;
        new IntersectionObserver(
            function (es) {
                sec.classList.toggle("play", es[0].isIntersecting);
            },
            { threshold: 0.25 },
        ).observe(sec);
        var book = sec.querySelector(".book3");
        if (!book) return;
        var M = 11.905,
            G = 0.451,
            C = 76.19,
            H = (C - G) / 2;
        var L = {
            full: [[0, 0, 100, 100]],
            one: [[M, M, C, C]],
            side: [
                [M, M, H, C],
                [M + H + G, M, H, C],
            ],
            stack: [
                [M, M, C, H],
                [M, M + H + G, C, H],
            ],
            grid: [
                [M, M, H, H],
                [M + H + G, M, H, H],
                [M, M + H + G, H, H],
                [M + H + G, M + H + G, H, H],
            ],
        };
        var spreads = [
            [
                [
                    "side",
                    [
                        "/landing/img/how-it-works/vertical-1.avif",
                        "/landing/img/how-it-works/vertical-2.avif",
                    ],
                ],
                ["one", ["/landing/img/how-it-works/1.avif"]],
            ],
            [
                ["one", ["/landing/img/how-it-works/6.avif"]],
                [
                    "stack",
                    [
                        "/landing/img/how-it-works/2.avif",
                        "/landing/img/how-it-works/3.avif",
                    ],
                ],
            ],
            [
                [
                    "grid",
                    [
                        "/landing/img/how-it-works/3.avif",
                        "/landing/img/how-it-works/6.avif",
                        "/landing/img/how-it-works/4.avif",
                        "/landing/img/how-it-works/5.avif",
                    ],
                ],
                ["full", ["/landing/img/how-it-works/cover.avif"]],
            ],
        ];
        function page(def) {
            return L[def[0]]
                .map(function (r, k) {
                    return (
                        '<div class="p" style="left:' +
                        r[0] +
                        "%;top:" +
                        r[1] +
                        "%;width:" +
                        r[2] +
                        "%;height:" +
                        r[3] +
                        '%"><img src="' +
                        def[1][k] +
                        '" alt=""></div>'
                    );
                })
                .join("");
        }
        var pl = book.querySelector(".pg3.l"),
            pr = book.querySelector(".pg3.r"),
            leaf = book.querySelector(".leaf3");
        var i = 0,
            n = spreads.length,
            busy = false,
            strips,
            live = false;
        function hold(els) {
            if (live)
                els.forEach(function (e) {
                    var t =
                        e === strips[0]
                            ? "rotateY(0deg) translateZ(0px)"
                            : "rotateY(0deg)";
                    e.animate([{ transform: t }, { transform: t }], {
                        duration: 1000,
                        fill: "forwards",
                    }).pause();
                });
        }
        function set() {
            var a = spreads[i],
                b = spreads[(i + 1) % n];
            pl.innerHTML = page(a[0]);
            pr.innerHTML = page(b[1]);
            strips = paperLeaf(leaf, page(a[1]), page(b[0]));
            hold(strips);
        }
        set();
        if (
            matchMedia("(prefers-reduced-motion: reduce)").matches ||
            !leaf.animate
        )
            return;
        live = true;
        hold(strips.concat([pl, pr]));
        var EASE = "cubic-bezier(.65, 0, .35, 1)",
            D = 1200 * bookTimingScale;
        function snap() {
            var s = book.style,
                d = window.devicePixelRatio || 1,
                px = function (v) {
                    return v.toFixed(4) + "px";
                };
            s.setProperty("--sw", "0px");
            s.setProperty("--sx", "0px");
            s.setProperty("--sy", "0px");
            var r = book.getBoundingClientRect();
            s.setProperty(
                "--sw",
                px((Math.round((r.width * d) / 12) * 12) / d - r.width),
            );
            r = book.getBoundingClientRect();
            s.setProperty(
                "--sx",
                px(Math.round((r.left + scrollX) * d) / d - scrollX - r.left),
            );
            s.setProperty(
                "--sy",
                px(Math.round((r.top + scrollY) * d) / d - scrollY - r.top),
            );
        }
        snap();
        listen(window, "resize", snap);
        if (window.ResizeObserver) {
            var ro = new ResizeObserver(function () {
                snap();
            });
            ro.observe(book.parentNode);
            ro.observe(document.body);
        }
        function flip() {
            if (
                busy ||
                document.hidden ||
                !sec.classList.contains("play") ||
                !book.getClientRects().length
            )
                return;
            busy = true;
            snap();
            bendTurn(strips, 0, -180, D, EASE, "").then(function () {
                if (!active) return;
                i = (i + 1) % n;
                set();
                busy = false;
            });
        }
        setInterval(flip, 2800 * bookTimingScale);
    })();
    function readingBook(vis) {
        var sp = vis && vis.querySelector(".spread");
        if (!sp) return;
        var L = sp.querySelector(".leaf.l"),
            R = sp.querySelector(".leaf.r");
        var M = 11.905,
            C = 76.19,
            G = 0.451,
            H = (C - G) / 2;
        function ph(x, y, w, h, src) {
            return (
                '<div class="ph" style="--x:' +
                x +
                ";--y:" +
                y +
                ";--w:" +
                w +
                ";--h:" +
                h +
                '"><img src="' +
                src +
                '" alt=""></div>'
            );
        }
        function full(a) {
            return ph(M, M, C, C, a);
        }
        function two(a, b) {
            return ph(M, M, H, C, a) + ph(M + H + G, M, H, C, b);
        }
        function four(a, b, c, d) {
            return (
                ph(M, M, H, H, a) +
                ph(M + H + G, M, H, H, b) +
                ph(M, M + H + G, H, H, c) +
                ph(M + H + G, M + H + G, H, H, d)
            );
        }
        var S = [
            { l: L.innerHTML, r: R.innerHTML },
            {
                l: full("/landing/img/pricing/meadow-friends.avif"),
                r: two(
                    "/landing/img/pricing/shepherd.avif",
                    "/landing/img/pricing/meadow-view.avif",
                ),
            },
            {
                l: full("/landing/img/pricing/alpine-meadow.avif"),
                r:
                    four(
                        "/landing/img/pricing/grazing-cow.avif",
                        "/landing/img/pricing/trail-lunch.avif",
                        "/landing/img/pricing/camp.avif",
                        "/landing/img/pricing/rest-stop.avif",
                    ) + '<div class="lcap">Lunch break</div>',
            },
            {
                l: two(
                    "/landing/img/pricing/sunrise-ascent.avif",
                    "/landing/img/pricing/summit-silhouette.avif",
                ),
                r: full("/landing/img/pricing/summit-selfie.avif"),
            },
            {
                l:
                    full("/landing/img/pricing/sunlit-peaks.avif") +
                    '<div class="lcap">A clear morning</div>',
                r: two(
                    "/landing/img/pricing/summit-portrait-red.avif",
                    "/landing/img/pricing/summit-portrait-black.avif",
                ),
            },
            {
                l: full("/landing/img/pricing/sunset.avif"),
                r: full("/landing/img/pricing/lake.avif"),
            },
        ];
        function el(cls) {
            var e = document.createElement("i");
            e.className = cls;
            sp.appendChild(e);
            return e;
        }
        var bl = el("bd l");
        el("bd r");
        var castL = el("cast l"),
            castR = el("cast r");
        if (
            !sp.animate ||
            matchMedia("(prefers-reduced-motion: reduce)").matches
        )
            return;
        var turn = document.createElement("div");
        turn.className = "turn";
        turn.setAttribute("aria-hidden", "true");
        turn.innerHTML =
            '<div class="face bb"></div><div class="face f cover"><img src="/landing/img/pricing/lake.avif" alt=""><i class="shade"></i></div><div class="face b">' +
            L.innerHTML +
            '<i class="shade"></i></div>';
        sp.appendChild(turn);
        L.style.visibility = "hidden";
        bl.style.opacity = "0";
        var X = "-25%";
        sp.style.transform = "translateX(" + X + ")";
        var E = "cubic-bezier(.65, 0, .35, 1)",
            P = "perspective(1800px) ",
            onScreen = false,
            wake = [];
        function live() {
            return onScreen && !document.hidden;
        }
        function rouse() {
            if (live()) {
                var w = wake;
                wake = [];
                w.forEach(function (f) {
                    f();
                });
            }
        }
        function until() {
            return live()
                ? Promise.resolve()
                : new Promise(function (r) {
                      wake.push(r);
                  });
        }
        function pause(ms) {
            return new Promise(function (r) {
                setTimeout(r, ms * bookTimingScale);
            }).then(until);
        }
        var pre = new IntersectionObserver(
            function (es) {
                if (!es[0].isIntersecting) return;
                pre.disconnect();
                S.forEach(function (s) {
                    (s.l + s.r).replace(/src="([^"]+)"/g, function (_, u) {
                        var i = new Image();
                        i.src = u;
                        if (i.decode) i.decode().catch(() => undefined);
                    });
                });
            },
            { rootMargin: "600px 0px" },
        );
        pre.observe(vis);
        new IntersectionObserver(
            function (es) {
                onScreen =
                    es[0].isIntersecting && es[0].intersectionRatio >= 0.35;
                rouse();
            },
            { threshold: [0, 0.35, 0.7] },
        ).observe(vis);
        listen(document, "visibilitychange", rouse);
        var first = new Promise(function (r) {
            var io = new IntersectionObserver(
                function (es) {
                    if (es[0].isIntersecting) {
                        io.disconnect();
                        r();
                    }
                },
                { threshold: 0.55 },
            );
            io.observe(vis);
        });
        function sides(t, D, frontFirst) {
            var first = [
                    { visibility: "visible" },
                    { visibility: "visible", offset: 0.5 },
                    { visibility: "hidden", offset: 0.5 },
                    { visibility: "hidden" },
                ],
                then = [
                    { visibility: "hidden" },
                    { visibility: "hidden", offset: 0.5 },
                    { visibility: "visible", offset: 0.5 },
                    { visibility: "visible" },
                ];
            t.querySelectorAll(".face").forEach(function (f) {
                var front = f.classList.contains("f");
                f.animate(front === frontFirst ? first : then, {
                    duration: D,
                    easing: E,
                    fill: "both",
                });
            });
        }
        turn.querySelectorAll(".face.b, .face.bb").forEach(function (f) {
            f.style.visibility = "hidden";
        });
        function open() {
            if (!active) return;
            var D = 1500 * bookTimingScale;
            sides(turn, D, true);
            var a = turn.animate(
                [
                    { transform: P + "rotateY(0deg) translateZ(0)" },
                    {
                        transform: P + "rotateY(-90deg) translateZ(2px)",
                        offset: 0.5,
                    },
                    { transform: P + "rotateY(-180deg) translateZ(0)" },
                ],
                { duration: D, easing: E, fill: "forwards" },
            );
            sp.animate(
                [
                    { transform: "translateX(" + X + ")" },
                    { transform: "translateX(0)" },
                ],
                { duration: D, easing: E, fill: "forwards" },
            );
            turn.querySelector(".f .shade").animate(
                [{ opacity: 0 }, { opacity: 1, offset: 0.5 }, { opacity: 1 }],
                { duration: D, easing: E, fill: "forwards" },
            );
            turn.querySelector(".b .shade").animate(
                [{ opacity: 1 }, { opacity: 1, offset: 0.5 }, { opacity: 0 }],
                { duration: D, easing: E, fill: "forwards" },
            );
            return a.finished
                .catch((error) => {
                    if (active) throw error;
                })
                .then(function () {
                    if (!active) return;
                    L.style.visibility = "";
                    bl.style.opacity = "";
                    sp.getAnimations().forEach(function (x) {
                        x.cancel();
                    });
                    sp.style.transform = "";
                    turn.remove();
                });
        }
        function leaf(from, to, D, k) {
            var fwd = to > from,
                t = document.createElement("div");
            t.className = "turn";
            t.setAttribute("aria-hidden", "true");
            var strips = paperLeaf(
                t,
                fwd ? S[from].r : S[to].r,
                fwd ? S[to].l : S[from].l,
                parseInt(getComputedStyle(vis).getPropertyValue("--ns")) || 6,
            );
            t.style.zIndex = 50 - k;
            sp.appendChild(t);
            t.querySelectorAll("img").forEach(function (i) {
                if (i.decode) i.decode().catch(() => undefined);
            });
            if (fwd) R.innerHTML = S[to].r;
            else L.innerHTML = S[to].l;
            var a = {
                finished: bendTurn(
                    strips,
                    fwd ? 0 : -180,
                    fwd ? -180 : 0,
                    D,
                    E,
                    P,
                    46,
                ),
            };
            var off = fwd ? castR : castL,
                on = fwd ? castL : castR;
            off.animate(
                [
                    { opacity: 0 },
                    { opacity: 1, offset: 0.18 },
                    { opacity: 0, offset: 0.5 },
                    { opacity: 0 },
                ],
                { duration: D, easing: "linear" },
            );
            on.animate(
                [
                    { opacity: 0 },
                    { opacity: 0, offset: 0.5 },
                    { opacity: 1, offset: 0.86 },
                    { opacity: 0 },
                ],
                { duration: D, easing: "linear" },
            );
            setTimeout(function () {
                t.style.zIndex = 50 + k;
            }, D / 2);
            return a.finished
                .catch((error) => {
                    if (active) throw error;
                })
                .then(function () {
                    if (!active) return;
                    if (fwd) L.innerHTML = S[to].l;
                    else R.innerHTML = S[to].r;
                    t.remove();
                });
        }
        function flip(i, j, D, gap) {
            D *= bookTimingScale;
            gap *= bookTimingScale;
            var step = j > i ? 1 : -1,
                n = Math.abs(j - i),
                done = [];
            for (var k = 0; k < n; k++)
                (function (k) {
                    done.push(
                        new Promise(function (r) {
                            setTimeout(r, k * gap);
                        }).then(function () {
                            if (!active) return;
                            return leaf(i + k * step, i + (k + 1) * step, D, k);
                        }),
                    );
                })(k);
            return Promise.all(done);
        }
        first
            .then(function () {
                if (!active) return;
                return new Promise(function (r) {
                    setTimeout(r, 300 * bookTimingScale);
                });
            })
            .then(open)
            .then(async function () {
                while (active) {
                    await pause(1400);
                    await flip(0, 1, 1100, 0);
                    await pause(1300);
                    await flip(1, 2, 1100, 0);
                    await pause(1100);
                    await flip(2, 5, 800, 170);
                    await pause(1900);
                    await flip(5, 0, 720, 120);
                }
            });
    }
    readingBook(root.querySelector(".offer .vis"));
    (function () {
        var box = root.querySelector(".opener");
        if (!box) return;
        var hero = box.querySelector(".hero"),
            run = box.querySelector(".bookrun"),
            pin = box.querySelector(".bookpin"),
            stage = box.querySelector(".bookstage");
        var mobile = html.classList.contains("mobile-hero"),
            anim = html.classList.contains("anim") || mobile;
        var prints = [].slice.call(stage.querySelectorAll(".print"));
        var data = [],
            target = 0,
            p = 0,
            raf = 0,
            tilt = 26,
            from = 0,
            span = 1,
            DRIFT = 0.5;
        function num(c, name) {
            return parseFloat(c.getPropertyValue(name));
        }
        var probe = document.createElement("i");
        probe.style.cssText =
            "position:absolute;visibility:hidden;height:0;left:0;top:0";
        hero.appendChild(probe);
        function px(v) {
            probe.style.width = v;
            return probe.offsetWidth;
        }
        function zr(el) {
            var r = el.getBoundingClientRect(),
                z = motion.ZF || 1;
            return {
                top: r.top / z,
                left: r.left / z,
                width: r.width / z,
                height: r.height / z,
            };
        }
        function measure() {
            tilt = num(getComputedStyle(box), "--tilt");
            if (isNaN(tilt)) tilt = 26;
            var z = motion.ZF || 1;
            var hr = zr(hero),
                rr = zr(run),
                sr = zr(stage);
            var heroTop = hr.top + scrollY / z,
                runTop = rr.top + scrollY / z;
            var stick = runTop - (parseFloat(getComputedStyle(pin).top) || 0);
            from = stick * 0.2;
            span = Math.max(
                1,
                stick + (run.offsetHeight - pin.offsetHeight) * 0.85 - from,
            );
            if (mobile) {
                from = zr(box).top + scrollY / z;
                span = px(getComputedStyle(box).getPropertyValue("--hero-run"));
            }
            var phone = matchMedia("(max-width: 900px)").matches;
            var sw = stage.offsetWidth,
                sh = stage.offsetHeight;
            data = prints.map(function (el) {
                var c = getComputedStyle(el);
                var w = el.offsetWidth,
                    h = el.offsetHeight,
                    l = el.offsetLeft,
                    t = el.offsetTop;
                var x = num(c, phone ? "--qx" : "--x"),
                    y = num(c, phone ? "--qy" : "--y");
                var dw = px(c.getPropertyValue(phone ? "--dwm" : "--dw")) || w;
                if (!el.querySelector(".stk")) {
                    var stk = document.createElement("i");
                    stk.className = "stk";
                    el.insertBefore(stk, el.firstChild);
                    stk.appendChild(el.querySelector("img"));
                }
                return {
                    ky: el.classList.contains("sel") ? 3.2 : 1,
                    l: l,
                    sw: sw,
                    sh: sh,
                    minY: 12 + (Math.hypot(w, h) * dw) / w / 2,
                    el: el,
                    stk: el.querySelector(".stk"),
                    w: w,
                    h: h,
                    ox: sw / 2 - l,
                    oy: sh - t,
                    s: dw / w,
                    r: num(c, "--r") || 0,
                    order: +el.dataset.order,
                    dx: hr.left + x * hr.width - (sr.left + l + w / 2),
                    deskY: heroTop + y * hr.height,
                    t: t,
                };
            });
        }
        function ease(k) {
            return k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
        }
        function clamp(v) {
            return Math.min(1, Math.max(0, v));
        }
        function rise(e) {
            var k = clamp(e / 0.18);
            return 1 - (1 - k) * (1 - k);
        }
        function placeStick(d, e, h, now, blend) {
            var a = tilt * e,
                z = h * 70;
            var dr = Math.sin(now / 1080 + d.order * 2) * h,
                db = Math.sin(now / 1350 + d.order) * h;
            var r =
                d.r * (0.88 * (1 - e) + 0.12 * Math.min(1, h + (1 - e))) +
                dr * 2;
            var sc = (d.s + (1 - d.s) * e) * (1 + 0.16 * h),
                cx = d.w / 2,
                cy = (d.h / 2) * (1 - e);
            var mx = d.dx * (1 - e),
                my = d.dy * Math.pow(1 - e, d.ky) + db * 5;
            var tl = d.order % 2 ? 1 : -1;
            d.el.style.transform =
                "translate3d(" +
                d.ox.toFixed(1) +
                "px," +
                d.oy.toFixed(1) +
                "px,0) rotateX(" +
                a.toFixed(2) +
                "deg) translate3d(" +
                (-d.ox).toFixed(1) +
                "px," +
                (-d.oy).toFixed(1) +
                "px," +
                z.toFixed(1) +
                "px) " +
                "translate(" +
                (cx + mx).toFixed(1) +
                "px," +
                (cy + my).toFixed(1) +
                "px) rotate(" +
                r.toFixed(2) +
                "deg) scale(" +
                sc.toFixed(4) +
                ") " +
                "rotateX(" +
                (h * 16).toFixed(2) +
                "deg) rotateY(" +
                (h * tl * 10).toFixed(2) +
                "deg) translate(" +
                (-cx).toFixed(1) +
                "px," +
                (-cy).toFixed(1) +
                "px)";
            d.el.style.willChange = e >= 1 && h <= 0 ? "auto" : "transform";
            var kb = e < 1 || h > 0 ? 1 : 1 - blend,
                border = mobile ? 3 : 6;
            kb = kb * kb * (3 - 2 * kb);
            d.el.style.setProperty(
                "--b",
                ((border / sc) * kb).toFixed(2) + "px",
            );
            d.el.style.setProperty("--ir", ((3 / sc) * kb).toFixed(2) + "px");
            d.el.style.borderRadius =
                (((border + 3) / sc) * kb).toFixed(2) + "px";
            if (d.stk) d.stk.style.background = kb > 0 ? "" : "transparent";
            var contact = clamp(h / 0.2),
                soft = contact * (0.3 + 0.35 * (1 - h)) * 0.62,
                hard = (1 - contact) * 0.55 * 0.62 * kb;
            var px = d.l + cx + mx,
                py = d.t + cy + my,
                ins = Math.min(px, d.sw - px, py, d.sh - py);
            var m = clamp((ins + 40) / 60),
                col =
                    Math.round(10 + 30 * m) +
                    "," +
                    Math.round(20 + 10 * m) +
                    "," +
                    Math.round(14 + 6 * m);
            var sh = [];
            if (soft > 0.004)
                sh.push(
                    ((28 * h) / sc).toFixed(1) +
                        "px " +
                        ((50 * h) / sc).toFixed(1) +
                        "px " +
                        ((14 + 14 * h) / sc).toFixed(1) +
                        "px " +
                        (-4 / sc).toFixed(1) +
                        "px rgba(" +
                        col +
                        "," +
                        soft.toFixed(3) +
                        ")",
                );
            if (hard > 0.004)
                sh.push(
                    (1 / sc).toFixed(1) +
                        "px " +
                        (2 / sc).toFixed(1) +
                        "px " +
                        (2 / sc).toFixed(1) +
                        "px rgba(" +
                        col +
                        "," +
                        hard.toFixed(3) +
                        ")",
                );
            d.el.style.boxShadow = sh.length ? sh.join(", ") : "none";
            d.el.style.zIndex = h > 0 || (e > 0 && e < 1) ? 5 : "";
        }
        var armed = false,
            blendStart = null;
        function stickTick(d, es, now, dt) {
            d.moving = false;
            if (!armed || d.e === undefined) {
                d.want = es >= 0.75;
                d.e = d.want ? 1 : es;
                d.v = 0;
                d.lf = d.want ? 0 : rise(d.e);
                d.f0 = -1e9;
            } else if (es >= 0.75 && !d.want) {
                d.want = true;
                d.f0 = now;
                d.e0 = d.e;
                d.lf0 = d.lf;
                d.T = 0.5 + 0.4 * (1 - d.e);
            } else if (es < 0.6 && d.want) d.want = false;
            if (d.want) {
                var q = clamp((now - d.f0) / 1000 / d.T),
                    tq = clamp(q / 0.75);
                d.e = d.e0 + (1 - d.e0) * (1 - Math.pow(1 - tq, 3));
                d.lf = d.lf0 * (1 - q * q * q);
                d.v = 0;
                if (q < 1) d.moving = true;
                else {
                    d.e = 1;
                    d.lf = 0;
                }
            } else {
                var w = Math.abs(es - d.e) > 0.06 ? 14 : 30,
                    s = dt / 1000,
                    n = Math.max(1, Math.ceil(s / 0.008)),
                    hh = s / n;
                for (var i = 0; i < n; i++) {
                    d.v += (w * w * (es - d.e) - 2 * w * d.v) * hh;
                    d.e += d.v * hh;
                }
                if (d.e > 1) {
                    d.e = 1;
                    d.v = 0;
                }
                if (Math.abs(es - d.e) < 0.001 && Math.abs(d.v) < 0.01) {
                    d.e = es;
                    d.v = 0;
                } else d.moving = true;
                var gh = rise(d.e);
                d.lf += (gh - d.lf) * (1 - Math.exp(-dt / 80));
                if (Math.abs(gh - d.lf) < 0.002) d.lf = gh;
                else d.moving = true;
            }
            if (d.e >= 1 && d.lf <= 0 && !d.in) {
                d.in = true;
            } else if ((d.e < 0.97 || d.lf > 0.05) && d.in) {
                d.in = false;
            }
            if (d.lf > 0.001 && d.e > 0) d.moving = true;
        }
        function tick() {
            raf = 0;
            var now = performance.now(),
                dt = Math.min(64, now - (tick.last || now));
            tick.last = now;
            p += (target - p) * (1 - Math.pow(0.8, dt / 16.667));
            if (Math.abs(target - p) < 0.0005) p = target;
            var z = motion.ZF || 1,
                stageY = stage.getBoundingClientRect().top / z,
                sy = scrollY / z,
                all = true,
                moving = false;
            data.forEach(function (d) {
                d.dy =
                    Math.max(d.minY, d.deskY - DRIFT * sy) -
                    (stageY + d.t + d.h / 2);
                var es = anim
                    ? ease(Math.min(1, Math.max(0, (p - d.order * 0.14) / 0.5)))
                    : 1;
                stickTick(d, es, now, dt);
                if (d.moving) moving = true;
                all = all && !!d.in;
            });
            if (all && blendStart === null)
                blendStart = armed ? now : now - 450;
            else if (!all) blendStart = null;
            var blend = all ? clamp((now - blendStart) / 450) : 0;
            if (all && blend < 1) moving = true;
            data.forEach(function (d) {
                placeStick(d, d.e, d.lf, now, blend);
            });
            if (all && !stage.classList.contains("full"))
                requestAnimationFrame(fitEnd);
            stage.classList.toggle("full", all);
            armed = true;
            if (p !== target || moving) raf = requestAnimationFrame(tick);
            else tick.last = 0;
        }
        function onScroll() {
            target = Math.min(
                1,
                Math.max(0, (scrollY / (motion.ZF || 1) - from) / span),
            );
            if (!raf) raf = requestAnimationFrame(tick);
        }
        var started = false;
        function start() {
            if (!active || started) return;
            started = true;
            measure();
            onScroll();
            p = target;
            tick();
            if (anim)
                requestAnimationFrame(function () {
                    box.classList.add("go");
                });
        }
        (document.fonts ? document.fonts.ready : Promise.resolve()).then(start);
        setTimeout(start, 1500);
        listen(window, "resize", function () {
            measure();
            onScroll();
            p = target;
            tick();
        });
        if (anim) listen(window, "scroll", onScroll, { passive: true });
        if (anim) {
            var lockAt = function () {
                return (from + span) * (motion.ZF || 1);
            };
            motion.heroEnd = lockAt;
            var settled = function () {
                return (
                    data.length > 0 &&
                    blendStart !== null &&
                    performance.now() - blendStart >= 450
                );
            };
            var held = function () {
                return started && scrollY >= lockAt() - 2 && !settled();
            };
            var stop = function (e) {
                if (held()) e.preventDefault();
            };
            listen(
                window,
                "wheel",
                function (e) {
                    if (e.deltaY > 0) stop(e);
                },
                { passive: false },
            );
            var ty = 0;
            listen(
                window,
                "touchstart",
                function (e) {
                    ty = e.touches[0].clientY;
                },
                { passive: true },
            );
            listen(
                window,
                "touchmove",
                function (e) {
                    if (e.touches[0].clientY < ty) stop(e);
                },
                { passive: false },
            );
            listen(window, "keydown", function (e) {
                if (
                    e.target.closest(
                        "input, textarea, select, button, a, summary, [contenteditable]",
                    )
                )
                    return;
                if (/^( |PageDown|ArrowDown|End)$/.test(e.key) && !e.shiftKey)
                    stop(e);
            });
            listen(
                window,
                "scroll",
                function () {
                    if (started && !settled() && scrollY > lockAt() + 2)
                        scrollTo({ top: lockAt(), behavior: "instant" });
                },
                { passive: true },
            );
            if (mobile) return;
            var next = root.querySelector("#" + "how"),
                gliding = false;
            var glideTo = function () {
                return Math.max(0, scrollY + next.getBoundingClientRect().top);
            };
            var glide = function () {
                gliding = true;
                var y0 = scrollY,
                    y1 = glideTo(),
                    t0 = performance.now(),
                    D = 1300;
                (function step(now) {
                    var k = Math.min(1, (now - t0) / D),
                        e =
                            k < 0.5
                                ? 4 * k * k * k
                                : 1 - Math.pow(-2 * k + 2, 3) / 2;
                    scrollTo({ top: y0 + (y1 - y0) * e, behavior: "instant" });
                    if (k < 1) requestAnimationFrame(step);
                    else gliding = false;
                })(t0);
            };
            var atEnd = function () {
                return (
                    started &&
                    settled() &&
                    scrollY >= lockAt() - 2 &&
                    scrollY < lockAt() + 60 * (motion.ZF || 1)
                );
            };
            var go = function (e) {
                if (gliding) {
                    e.preventDefault();
                    return;
                }
                if (atEnd()) {
                    e.preventDefault();
                    glide();
                }
            };
            listen(
                window,
                "touchmove",
                function (e) {
                    if (e.touches[0].clientY < ty || gliding) go(e);
                },
                { passive: false },
            );
        }
    })();
    (function () {
        var s = root.querySelector("#" + "pricing");
        if (
            !s ||
            !("IntersectionObserver" in window) ||
            matchMedia("(prefers-reduced-motion: reduce)").matches
        )
            return;
        s.classList.add("rv-on");
        new IntersectionObserver(
            function (es) {
                es.forEach(function (e) {
                    if (e.isIntersecting) s.classList.add("in");
                    else if (e.boundingClientRect.top > 0)
                        s.classList.remove("in");
                });
            },
            { threshold: 0.12 },
        ).observe(s);
    })();
    function fitEnd() {
        var o = root.querySelector(".opener"),
            c = root.querySelector(".opener .hcta");
        if (!o || !c || !matchMedia("(min-width: 901px)").matches) return;
        var z = motion.ZF || 1,
            old =
                parseFloat(getComputedStyle(o).getPropertyValue("--fit")) || 0;
        var ty =
            parseFloat(
                (getComputedStyle(c).translate || "0 0").split(" ")[1],
            ) || 0;
        var bottom = c.getBoundingClientRect().bottom / z - ty + old,
            room = innerHeight / z - 96;
        var st = root.querySelector(".opener .bookstage"),
            h = st.offsetHeight;
        var fit = Math.max(0, Math.min(bottom - room, 0.25 * h));
        o.style.setProperty("--fit", Math.round(fit) + "px");
    }
    listen(window, "resize", function () {
        requestAnimationFrame(fitEnd);
    });
    (function () {
        var m = root.querySelector(".opener .hmore"),
            pin = root.querySelector(".bookpin"),
            raf = 0;
        if (!m || !pin) return;
        var op = root.querySelector(".opener");
        function place() {
            raf = 0;
            var z = motion.ZF || 1,
                foot = Math.min(
                    innerHeight,
                    op ? op.getBoundingClientRect().bottom : innerHeight,
                );
            m.style.top =
                Math.round((foot - pin.getBoundingClientRect().top) / z - 52) +
                "px";
        }
        function ask() {
            raf = raf || requestAnimationFrame(place);
        }
        place();
        listen(window, "scroll", ask, { passive: true });
        listen(window, "resize", ask);
    })();
    (function () {
        var n = root.querySelector("nav"),
            o = root.querySelector(".opener"),
            last = scrollY / (motion.ZF || 1);
        function f() {
            var z = motion.ZF || 1,
                y = scrollY / z,
                green =
                    !!o &&
                    o.getBoundingClientRect().bottom / z > n.offsetHeight;
            n.classList.toggle("on-green", green);
            var white = ["how", "pricing"].some(function (id) {
                var e = root.querySelector("#" + id),
                    r = e && e.getBoundingClientRect();
                return (
                    !!r &&
                    r.top / z <= n.offsetHeight &&
                    r.bottom / z > n.offsetHeight
                );
            });
            n.classList.toggle("on-white", white);
            var footer = root.querySelector("#footer");
            n.classList.toggle(
                "on-foot",
                !!footer &&
                    footer.getBoundingClientRect().top / z < n.offsetHeight + 8,
            );
            if (green && matchMedia("(min-width: 901px)").matches) {
                n.classList.remove("away");
                n.style.transition = "none";
                n.style.transform = "translateY(" + -Math.min(y, 200) + "px)";
                last = y;
                return;
            }
            n.style.transform = "";
            n.style.transition = "";
            if (Math.abs(y - last) > 4) {
                n.classList.toggle(
                    "away",
                    green && y > last && y > n.offsetHeight,
                );
                last = y;
            }
        }
        f();
        listen(window, "scroll", f, { passive: true });
    })();
    (function () {
        var cv = root.querySelector(".sky .lvc"),
            sky = root.querySelector(".sky"),
            foot = root.querySelector("#footer"),
            green = root.querySelector(".opener");
        if (!cv || !cv.getContext) return;
        var ctx = cv.getContext("2d"),
            still = matchMedia("(prefers-reduced-motion: reduce)").matches;
        var seed = 7;
        function rnd() {
            seed = (seed * 16807) % 2147483647;
            return (seed - 1) / 2147483646;
        }
        function rr(a, b) {
            return a + (b - a) * rnd();
        }
        function grow(len, n, droop, leafL) {
            var segs = [],
                side = rnd() < 0.5 ? -1 : 1;
            for (var i = 0; i < n; i++) {
                var seg = {
                    len: len / n,
                    a: i ? droop * rr(0.6, 1.3) : 0,
                    sw: rr(0.006, 0.012),
                    ph: rnd() * 6,
                    leaves: [],
                    twigs: [],
                };
                var k = 2 + Math.floor(rnd() * 3);
                for (var j = 0; j < k; j++)
                    seg.leaves.push(leaf(rr(0.1, 0.95), j % 2 ? 1 : -1, leafL));
                var nt = i ? 2 : 1;
                for (var q = 0; q < nt; q++) {
                    side = -side;
                    var tw = {
                        at: rr(0.15, 0.9),
                        a: side * rr(0.45, 1.05),
                        len: len * rr(0.16, 0.26),
                        sw: rr(0.03, 0.06),
                        ph: rnd() * 6,
                        leaves: [],
                    };
                    var m = 5 + Math.floor(rnd() * 5);
                    for (j = 0; j < m; j++)
                        tw.leaves.push(
                            leaf(
                                j === m - 1 ? 1 : rr(0.12, 0.96),
                                j === m - 1 ? 0 : j % 2 ? 1 : -1,
                                leafL * rr(0.8, 1.15),
                            ),
                        );
                    seg.twigs.push(tw);
                }
                segs.push(seg);
            }
            return segs;
        }
        function leaf(at, side, L) {
            return {
                at: at,
                a: side ? side * rr(0.45, 1.0) : rr(-0.15, 0.15),
                L: L * rr(0.75, 1.2),
                w: rr(0.5, 0.62),
                fa: rr(0.12, 0.26),
                fw: rr(2.2, 5.2),
                ph: rnd() * 6.28,
                tw: rr(1.1, 2.6),
                tp: rnd() * 6.28,
            };
        }
        var B = [
            {
                x: -0.04,
                y: -0.02,
                a: 0.2,
                len: 0.5,
                n: 5,
                droop: 0.06,
                L: 0.062,
                z: 0.2,
            },
            {
                x: 1.04,
                y: -0.05,
                a: 2.55,
                len: 0.3,
                n: 4,
                droop: -0.06,
                L: 0.068,
                z: 0.85,
            },
        ].map(function (b) {
            b.segs = grow(b.len, b.n, b.droop, b.L);
            return b;
        });
        var PK = 1.4,
            PX = -0.265,
            PY = -0.009;
        var layers = [0, 1].map(function () {
            var c = document.createElement("canvas");
            return { c: c, x: c.getContext("2d") };
        });
        var bars = document.createElement("canvas"),
            W = 0,
            H = 0,
            S = 0.34,
            U = 1,
            F = 1,
            FH = 1,
            t0 = performance.now(),
            raf = 0,
            onScreen = true;
        var CW = 1728,
            CH = 1117;
        function size() {
            var r = cv.getBoundingClientRect();
            S = innerWidth < 700 ? 0.5 : 0.34;
            W = Math.max(2, Math.round(r.width * S));
            H = Math.max(2, Math.round(r.height * S));
            var cw = CW * S * (motion.ZF || 1),
                ch = CH * S * (motion.ZF || 1);
            F = W <= cw ? W : Math.round(cw * Math.pow(W / cw, 0.25));
            FH = H <= ch ? H : Math.round(ch * Math.pow(H / ch, 0.25));
            var shL = Math.min((W - F) / 2, 0.19 * F),
                shR = Math.min((W - F) / 2, 0.15 * F);
            var tall = FH > F * 1.3;
            U = Math.min(Math.max(F, FH), F * 1.6);
            B.forEach(function (b) {
                var x = (PX + PK * b.x) * F;
                b.ax = b.x > 0.5 ? W - (F - x) - shR : x + shL;
                b.ay = (PY + PK * b.y) * FH;
                if (tall) b.ay += FH * 0.12;
            });
            [cv, bars]
                .concat(
                    layers.map(function (l) {
                        return l.c;
                    }),
                )
                .forEach(function (c) {
                    c.width = W;
                    c.height = H;
                });
            var b = bars.getContext("2d");
            b.clearRect(0, 0, W, H);
            b.filter = "blur(" + (FH * 0.012).toFixed(1) + "px)";
            b.strokeStyle = "#000";
            b.lineCap = "butt";
            b.lineWidth = FH * 0.034;
            b.globalAlpha = 0.78;
            if (!tall)
                [
                    [0.38, 0.66, 1.08, 0.96],
                    [0.52, 0.88, 1.08, 1.12],
                ].forEach(function (l) {
                    b.beginPath();
                    b.moveTo(W - (1 - l[0]) * F - shR, H - (1 - l[1]) * FH);
                    b.lineTo(W - (1 - l[2]) * F, H - (1 - l[3]) * FH);
                    b.stroke();
                });
            b.filter = "none";
        }
        function wind(t, x) {
            return (
                0.55 * Math.sin(t * 0.61 + x * 2.1) +
                0.3 * Math.sin(t * 1.37 + 1.7 + x * 1.3) +
                0.15 * Math.sin(t * 2.9 + x * 4)
            );
        }
        function gust(t) {
            return 0.55 + 0.45 * Math.sin(t * 0.23) * Math.sin(t * 0.37 + 1);
        }
        function drawLeaf(c, f, t, g, wv) {
            var L = f.L * U,
                flut =
                    f.fa *
                    Math.sin(t * f.fw + f.ph) *
                    (0.35 + 0.9 * g * Math.min(1, Math.abs(wv) + 0.3));
            var turn =
                Math.pow(Math.max(0, Math.sin(t * f.tw + f.tp)), 6) * 0.6 * g;
            c.save();
            c.rotate(f.a + flut);
            c.scale(1, 1 - turn);
            var w = L * f.w * 0.5;
            c.beginPath();
            c.moveTo(0, 0);
            c.lineTo(L * 0.1, 0);
            c.bezierCurveTo(L * 0.26, -w * 1.05, L * 0.72, -w * 0.95, L, 0);
            c.bezierCurveTo(L * 0.72, w * 0.95, L * 0.26, w * 1.05, L * 0.1, 0);
            c.fill();
            c.restore();
        }
        function drawBranch(c, b, t, g) {
            c.save();
            c.translate(b.ax, b.ay);
            c.scale(PK, PK);
            c.rotate(b.a);
            c.lineCap = "round";
            b.segs.forEach(function (sg, i) {
                var wv = wind(t + sg.ph * 0.1, b.x + i * 0.3),
                    l = sg.len * U;
                c.rotate(sg.a + sg.sw * wv * (0.6 + 0.8 * g));
                c.lineWidth = Math.max(
                    1,
                    U * 0.0042 * (1 - (i / b.segs.length) * 0.6),
                );
                c.beginPath();
                c.moveTo(0, 0);
                c.lineTo(l, 0);
                c.stroke();
                sg.twigs.forEach(function (tw) {
                    c.save();
                    c.translate(tw.at * l, 0);
                    c.rotate(
                        tw.a +
                            tw.sw * wind(t * 1.5 + tw.ph, b.x + i) * (0.5 + g),
                    );
                    var tl = tw.len * U;
                    c.lineWidth = Math.max(0.7, U * 0.0018);
                    c.beginPath();
                    c.moveTo(0, 0);
                    c.lineTo(tl, 0);
                    c.stroke();
                    tw.leaves.forEach(function (f) {
                        c.save();
                        c.translate(f.at * tl, 0);
                        drawLeaf(c, f, t, g, wv);
                        c.restore();
                    });
                    c.restore();
                });
                sg.leaves.forEach(function (f) {
                    c.save();
                    c.translate(f.at * l, 0);
                    drawLeaf(c, f, t, g, wv);
                    c.restore();
                });
                c.translate(l, 0);
            });
            c.restore();
        }
        function frame(now) {
            raf = 0;
            var t = still ? 0 : (now - t0) / 1000,
                g = gust(t);
            layers.forEach(function (l) {
                l.x.setTransform(1, 0, 0, 1, 0, 0);
                l.x.clearRect(0, 0, W, H);
                l.x.fillStyle = l.x.strokeStyle = "#000";
            });
            B.forEach(function (b) {
                drawBranch(layers[b.z < 0.4 ? 0 : 1].x, b, t, g);
            });
            ctx.clearRect(0, 0, W, H);
            ctx.filter = "none";
            ctx.globalAlpha = 1;
            ctx.drawImage(bars, 0, 0);
            [
                [0.003, 1],
                [0.0105, 0.7],
            ].forEach(function (p, i) {
                ctx.filter = "blur(" + (U * p[0]).toFixed(2) + "px)";
                ctx.globalAlpha = p[1];
                ctx.drawImage(layers[i].c, 0, 0);
            });
            ctx.filter = "none";
            ctx.globalAlpha = 1;
            if (!still && onScreen && !document.hidden)
                raf = requestAnimationFrame(frame);
        }
        function kick() {
            if (!raf) raf = requestAnimationFrame(frame);
        }
        size();
        kick();
        var rt = 0;
        listen(window, "resize", function () {
            clearTimeout(rt);
            rt = setTimeout(function () {
                size();
                kick();
            }, 120);
        });
        function clip() {
            var z = motion.ZF || 1,
                f = foot ? foot.getBoundingClientRect().top : innerHeight;
            onScreen = f > 0;
            sky.style.clipPath =
                f >= innerHeight
                    ? ""
                    : "inset(0 0 " +
                      Math.ceil((innerHeight - Math.max(0, f)) / z) +
                      "px 0)";
            var g = green
                ? Math.round(green.getBoundingClientRect().bottom)
                : innerHeight;
            sky.style.webkitMaskImage = sky.style.maskImage =
                g >= innerHeight
                    ? ""
                    : "linear-gradient(#000 " +
                      Math.round(g / z) +
                      "px, rgba(0, 0, 0, .65) " +
                      (Math.round(g / z) + 96) +
                      "px)";
            if (onScreen) kick();
        }
        clip();
        listen(window, "scroll", clip, { passive: true });
        listen(window, "resize", clip);
        listen(document, "visibilitychange", function () {
            if (!document.hidden) kick();
        });
    })();
    (function () {
        var list = root.querySelector(".faq .list");
        var all = Array.from(list.querySelectorAll("details"));
        function reserveSpace() {
            var measure = list.cloneNode(true);
            measure.style.cssText =
                "position:absolute;visibility:hidden;pointer-events:none;min-height:0;width:" +
                getComputedStyle(list).width;
            measure.setAttribute("aria-hidden", "true");
            var items = Array.from(measure.querySelectorAll("details"));
            items.forEach(function (d) {
                d.removeAttribute("name");
                d.classList.remove("folding");
                d.open = false;
            });
            list.after(measure);
            var collapsed = measure.offsetHeight;
            var expanded = collapsed;
            items.forEach(function (d) {
                d.open = true;
                expanded = Math.max(expanded, measure.offsetHeight);
                d.open = false;
            });
            list.style.setProperty("--faq-expanded-height", expanded + "px");
            measure.remove();
        }
        var width = 0;
        new ResizeObserver(function (entries) {
            var next = entries[0].contentRect.width;
            if (next !== width) {
                width = next;
                reserveSpace();
            }
        }).observe(list);
        document.fonts.ready.then(function () {
            if (active) reserveSpace();
        });
        if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
            all.forEach(function (d) {
                listen(d, "toggle", function () {
                    if (d.open)
                        all.forEach(function (o) {
                            if (o !== d) o.open = false;
                        });
                });
            });
            return;
        }
        var movements = new Map();
        var timing = { duration: 420, easing: "cubic-bezier(.16, 1, .3, 1)" };
        function setOpen(d, expanded) {
            var summary = d.querySelector("summary");
            var height = getComputedStyle(d).height;
            var padding = getComputedStyle(summary).paddingBottom;
            var previous = movements.get(d);
            if (previous) {
                previous.height.onfinish = null;
                previous.height.cancel();
                previous.summary.cancel();
            }
            d.classList.remove("folding");
            d.open = expanded;
            var targetHeight = getComputedStyle(d).height;
            var targetPadding = getComputedStyle(summary).paddingBottom;
            if (!expanded) {
                d.open = true;
                d.classList.add("folding");
            }
            d.style.overflow = "clip";
            var movement = {
                height: d.animate(
                    [{ height }, { height: targetHeight }],
                    timing,
                ),
                summary: summary.animate(
                    [
                        { paddingBottom: padding },
                        { paddingBottom: targetPadding },
                    ],
                    timing,
                ),
            };
            movements.set(d, movement);
            movement.height.onfinish = function () {
                d.open = expanded;
                d.classList.remove("folding");
                d.style.overflow = "";
                movements.delete(d);
            };
        }
        all.forEach(function (d) {
            d.removeAttribute("name");
            listen(d.querySelector("summary"), "click", function (e) {
                e.preventDefault();
                var expanded = !d.open || d.classList.contains("folding");
                if (expanded)
                    all.forEach(function (o) {
                        if (
                            o !== d &&
                            o.open &&
                            !o.classList.contains("folding")
                        )
                            setOpen(o, false);
                    });
                setOpen(d, expanded);
            });
        });
    })();
    (function () {
        var stage = root.querySelector(".opener .bookstage");
        if (!stage || !html.matches(".anim, .mobile-hero")) {
            document.body.classList.add("splashed", "greened");
            return;
        }
        function check() {
            var green = stage.classList.contains("full");
            document.body.classList.toggle("splashed", green);
            document.body.classList.toggle("greened", green);
        }
        new MutationObserver(check).observe(stage, {
            attributes: true,
            attributeFilter: ["class"],
        });
        check();
    })();
    (function () {
        if (
            !("IntersectionObserver" in window) ||
            matchMedia("(prefers-reduced-motion: reduce)").matches
        )
            return;
        document.documentElement.classList.add("rv-js");
        var io = new IntersectionObserver(
            function (es) {
                es.forEach(function (e) {
                    var t = e.target.rvFor || e.target;
                    if (e.isIntersecting) t.classList.add("in");
                    else if (e.boundingClientRect.top > 0)
                        t.classList.remove("in");
                });
            },
            { threshold: 0.15, rootMargin: "0px 0px -6% 0px" },
        );
        root.querySelectorAll("[data-rv]").forEach(function (el) {
            io.observe(el);
        });
    })();
    (function () {
        var J = root.querySelector(".journey"),
            html = document.documentElement;
        if (
            !J ||
            !html.classList.contains("anim") ||
            !matchMedia("(min-width: 901px)").matches
        )
            return;
        html.classList.add("jon");
        var stage = J.querySelector(".jstage"),
            steps = J.querySelectorAll(".jsteps li"),
            ph = J.querySelectorAll(".jph"),
            pill = J.querySelector(".jpill"),
            layouts = J.querySelectorAll(".jlay"),
            book = J.querySelector(".jbook"),
            leaf = J.querySelector(".jleaf"),
            dims = J.querySelectorAll(".jdim path"),
            labs = J.querySelectorAll(".jlab"),
            arranged = J.querySelector(".arranged-note"),
            h = J.querySelector(".jh");
        function cl(x) {
            return x < 0 ? 0 : x > 1 ? 1 : x;
        }
        function seg(p, a, b) {
            return cl((p - a) / (b - a));
        }
        function io(t) {
            return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
        }
        function out(t) {
            return 1 - Math.pow(1 - t, 3);
        }
        function back(t) {
            var c = 1.4;
            return 1 + (c + 1) * Math.pow(t - 1, 3) + c * Math.pow(t - 1, 2);
        }
        function mix(a, b, t) {
            return a + (b - a) * t;
        }
        var S = 16.28,
            B = 32.76;
        var slot = [
                [12.12, 24.12, B, B],
                [55.12, 24.12, S, S],
                [71.6, 24.12, S, S],
                [55.12, 40.6, S, S],
                [71.6, 40.6, S, S],
                [12.12, 24.12, B, B],
                [55.12, 24.12, S, B],
                [71.6, 24.12, S, B],
            ],
            loose = [
                [21, 31, -8],
                [41, 25, 6],
                [63, 28, -4],
                [82, 35, 9],
                [17, 55, 7],
                [38, 52, -6],
                [60, 56, 5],
                [81, 60, -9],
            ],
            PR = 15;
        var u = 1,
            p = -1,
            raf = 0;
        var turn = J.querySelector(".jturn");
        function size() {
            u = stage.offsetWidth / 100;
            ph.forEach(function (e, i) {
                e.style.width = slot[i][2] * u + "px";
                e.style.height = slot[i][3] * u + "px";
            });
            p = -1;
            draw();
        }
        function draw() {
            raf = 0;
            var r = J.getBoundingClientRect(),
                span = r.height - innerHeight,
                q = motion.storyAtStart ? 0 : cl(-r.top / (span || 1));
            if (Math.abs(q - p) < 0.0004) return;
            p = q;
            J.style.setProperty("--jp", q.toFixed(4));
            var st = q < 0.4 ? 0 : q < 0.8 ? 1 : 2;
            steps.forEach(function (li, i) {
                li.classList.toggle("on", i === st);
            });
            h.style.setProperty("--uw", (1 - io(seg(q, 0, 0.06))).toFixed(3));
            pill.style.setProperty("--ty", seg(q, 0.02, 0.15).toFixed(3));
            var press = seg(q, 0.16, 0.19);
            pill.style.setProperty(
                "--gs",
                (1 - Math.sin(press * Math.PI) * 0.1).toFixed(3),
            );
            var up = io(seg(q, 0.2, 0.28)),
                po = seg(q, 0.38, 0.44);
            pill.style.opacity = 1 - po;
            pill.style.transform =
                "translateY(" +
                ((1 - up) * 30.3 - po * 3) * u +
                "px) scale(" +
                (1 + (1 - up) * 0.14) * (1 - po * 0.06) +
                ")";
            var bi = io(seg(q, 0.37, 0.47));
            var photoCount = q < 0.66 ? 4 : 2,
                lo =
                    io(seg(q, 0.43, 0.49)) *
                    (1 - io(seg(q, 0.62, 0.64)) + io(seg(q, 0.69, 0.71))) *
                    (1 - io(seg(q, 0.78, 0.81)));
            layouts.forEach(function (e) {
                e.style.opacity =
                    Number(e.dataset.photoCount) === photoCount ? lo : 0;
                e.style.transform = "translateY(" + (1 - lo) * 2 * u + "px)";
            });
            ph.forEach(function (e, i) {
                var w = slot[i][2],
                    hh = slot[i][3],
                    L = loose[i],
                    b = back(seg(q, 0.28 + i * 0.012, 0.38 + i * 0.012)),
                    f0 = i < 5 ? 0.45 + i * 0.024 : 0.685 + (i - 5) * 0.02,
                    f = io(seg(q, f0, f0 + (i < 5 ? 0.08 : 0.065)));
                if (i > 5) {
                    w = mix(hh, w, f);
                    e.style.width = w * u + "px";
                }
                var gx = 50 - w / 2,
                    gy = 7.5 - hh / 2,
                    lx = L[0] - w / 2,
                    ly = L[1] - hh / 2,
                    ls = PR / Math.max(w, hh),
                    x = mix(mix(gx, lx, b), slot[i][0], f),
                    y = mix(mix(gy, ly, b), slot[i][1], f),
                    sc = mix(mix(0.06, ls, b), 1, f),
                    rot = mix(L[2] * b, 0, f),
                    lift = Math.sin(f * Math.PI);
                sc *= 1 + lift * 0.12;
                if (i > 4) {
                    var pk = io(seg(q, 0.38, 0.47)),
                        W = [
                            [24, 69, -9],
                            [48, 71, 5],
                            [72, 69, -6],
                        ][i - 5],
                        pw = 11 / Math.max(w, hh);
                    x = mix(x, W[0] - w / 2, pk * (1 - f));
                    y = mix(y, W[1] - hh / 2, pk * (1 - f));
                    rot = mix(rot, W[2], pk * (1 - f));
                    sc = mix(sc, pw, pk * (1 - f));
                }
                var op =
                    seg(q, 0.28 + i * 0.012, 0.31 + i * 0.012) *
                    (q >= (i < 5 ? 0.63 : 0.812) ? 0 : 1);
                e.style.opacity = op;
                e.style.transform =
                    "translate(" +
                    x * u +
                    "px," +
                    y * u +
                    "px) rotate(" +
                    rot +
                    "deg) scale(" +
                    sc +
                    ")";
                var bw = ((1 - f) * 0.9 * u) / sc;
                e.style.boxShadow =
                    "0 0 0 " +
                    bw.toFixed(2) +
                    "px #fff, 0 " +
                    (((1 - f) * 1.4 + lift) * u) / sc +
                    "px " +
                    (((1 - f) * 2.6 + lift * 2) * u) / sc +
                    "px rgba(0,30,8," +
                    (0.35 * (1 - f) + 0.2 * lift) +
                    ")";
            });
            arranged.style.setProperty(
                "--ao",
                (
                    out(seg(q, 0.445, 0.485)) *
                    (1 - io(seg(q, 0.8, 0.84)))
                ).toFixed(3),
            );
            J.classList.toggle("landed1", q >= 0.63);
            J.classList.toggle("landed2", q >= 0.8);
            turn.style.transform =
                "translateZ(1px) rotateY(" +
                180 * (1 - io(seg(q, 0.63, 0.69))) +
                "deg)";
            var sh = io(seg(q, 0.81, 0.89)),
                mv = io(seg(q, 0.88, 0.95));
            leaf.style.transform =
                "translateZ(1px) rotateY(" + 180 * sh + "deg)";
            book.style.opacity = bi;
            book.style.transform =
                "translate(" +
                -21.5 * u * mv +
                "px," +
                (1 - bi) * 4 * u +
                "px) scale(" +
                mix(0.94, 1, bi) * mix(1, 1.12, mv) +
                ")";
            dims.forEach(function (e, i) {
                e.style.setProperty(
                    "--dd",
                    (
                        1 - io(seg(q, 0.9 + i * 0.012, 0.945 + i * 0.012))
                    ).toFixed(3),
                );
            });
            labs.forEach(function (e, i) {
                e.style.setProperty(
                    "--lo",
                    out(seg(q, 0.94 + i * 0.015, 0.985 + i * 0.005)).toFixed(3),
                );
            });
        }
        function tick() {
            if (!raf) raf = requestAnimationFrame(draw);
        }
        listen(window, "scroll", tick, { passive: true });
        listen(window, "resize", size);
        size();
        var idle = 0,
            auto = 0;
        function span() {
            var r = J.getBoundingClientRect();
            return { top: r.top + scrollY, len: r.height - innerHeight };
        }
        function inStory() {
            var r = J.getBoundingClientRect();
            return r.top <= 2 && r.bottom > innerHeight + 4;
        }
        function stopAuto() {
            if (auto) {
                cancelAnimationFrame(auto);
                auto = 0;
            }
        }
        var lastUser = 0;
        function arm() {
            clearTimeout(idle);
            idle = setTimeout(
                go,
                Math.max(0, 1500 - (performance.now() - lastUser)),
            );
        }
        function go() {
            if (!inStory() || document.hidden) return;
            var sp = span(),
                last = performance.now(),
                pos = scrollY;
            (function glide(now) {
                var dt = Math.min(50, now - last);
                last = now;
                pos += (sp.len / 12000) * dt;
                if (pos >= sp.top + sp.len) {
                    scrollTo({ top: sp.top + sp.len, behavior: "instant" });
                    auto = 0;
                    return;
                }
                scrollTo({ top: pos, behavior: "instant" });
                auto = requestAnimationFrame(glide);
            })(last);
        }
        function user(e) {
            if (
                e &&
                e.type === "wheel" &&
                performance.now() < (motion.foldQuiet || 0)
            )
                return;
            lastUser = performance.now();
            stopAuto();
            arm();
        }
        listen(window, "foldstop", function () {
            lastUser = 0;
            stopAuto();
            clearTimeout(idle);
            if (inStory()) go();
        });
        ["wheel", "touchstart", "keydown", "pointerdown"].forEach(function (t) {
            listen(window, t, user, { passive: true });
        });
        listen(
            window,
            "scroll",
            function () {
                if (!auto && inStory()) arm();
            },
            { passive: true },
        );
        arm();
    })();
    (function () {
        if (
            !matchMedia("(hover: hover) and (pointer: fine)").matches ||
            matchMedia("(prefers-reduced-motion: reduce)").matches
        )
            return;
        var L = document.createElement("div");
        L.className = "dotlamp";
        L.setAttribute("aria-hidden", "true");
        root.prepend(L);
        var tx = -999,
            ty = -999,
            x = -999,
            y = -999,
            r = 150,
            raf = 0,
            z = function () {
                return motion.ZF || 1;
            };
        function step() {
            var dx = tx - x,
                dy = ty - y,
                v = Math.hypot(dx, dy);
            x += dx * 0.18;
            y += dy * 0.18;
            r += (Math.min(260, 150 + v * 0.9) - r) * 0.12;
            L.style.setProperty("--mx", x.toFixed(1) + "px");
            L.style.setProperty("--my", y.toFixed(1) + "px");
            L.style.setProperty("--lr", r.toFixed(0) + "px");
            raf =
                v > 0.3 || Math.abs(r - 150) > 0.5
                    ? requestAnimationFrame(step)
                    : 0;
        }
        listen(
            window,
            "pointermove",
            function (e) {
                tx = e.clientX / z();
                ty = e.clientY / z();
                if (x < -900) {
                    x = tx;
                    y = ty;
                }
                L.classList.add("on");
                if (!raf) raf = requestAnimationFrame(step);
            },
            { passive: true },
        );
        listen(document.documentElement, "pointerleave", function () {
            L.classList.remove("on");
        });
    })();

    (function () {
        var de = document.documentElement;
        var mobile = matchMedia("(max-width: 900px)").matches;
        if (!de.classList.contains("anim") && !mobile) return;
        var busy = false,
            draining = false,
            lastWheel = 0,
            endedAt = 0,
            lastAbs = 0;
        function vh() {
            return innerHeight;
        }
        function top(el) {
            return el.getBoundingClientRect().top + scrollY;
        }
        function zones() {
            if (mobile) return [];
            var z = [],
                j =
                    de.classList.contains("jon") &&
                    root.querySelector(".journey");
            if (motion.heroEnd) z.push([0, motion.heroEnd()]);
            if (j) {
                var t = top(j);
                z.push([
                    t,
                    t + j.getBoundingClientRect().height - vh(),
                    "story",
                ]);
            }
            return z;
        }
        function stops() {
            var max = de.scrollHeight - vh(),
                list = [],
                z = zones();
            if (motion.heroEnd) list.push(motion.heroEnd());
            if (mobile) {
                list.push(0, top(root.querySelector(".bookrun")));
                list.push(top(root.querySelector(".closing-cta")));
                root.querySelectorAll(".steps .step + .step").forEach(
                    function (step) {
                        list.push(top(step));
                    },
                );
            }
            ["#pricing", "#how", "#faq"].forEach(function (q) {
                var e = root.querySelector(q);
                if (e) list.push(top(e));
            });
            z.forEach(function (r) {
                list.push(r[0], r[1]);
            });
            list.push(max);
            list = list
                .map(function (y) {
                    return Math.round(Math.min(max, Math.max(0, y)));
                })
                .sort(function (a, b) {
                    return a - b;
                });
            var out = [];
            list.forEach(function (y) {
                var p = out[out.length - 1];
                if (p !== undefined && y - p < 40) return;
                if (
                    p !== undefined &&
                    y - p > vh() * 1.1 &&
                    !z.some(function (r) {
                        return p >= r[0] - 2 && y <= r[1] + 2;
                    })
                ) {
                    for (
                        var k = p + vh() * 0.9;
                        k < y - vh() * 0.35;
                        k += vh() * 0.9
                    )
                        out.push(Math.round(Math.min(k, y - vh() * 0.35)));
                }
                out.push(y);
            });
            return out;
        }
        function inZone(y, dir) {
            return zones().some(function (r) {
                return dir > 0
                    ? r[2] && y >= r[0] - 2 && y < r[1] - 2
                    : !r[2] && y > r[0] + 2 && y <= r[1] + 2;
            });
        }
        function glide(to, done, DD) {
            busy = true;
            var y0 = scrollY,
                d = to - y0,
                t0 = performance.now(),
                D =
                    mobile &&
                    matchMedia("(prefers-reduced-motion: reduce)").matches
                        ? 1
                        : DD ||
                          Math.min(
                              1100,
                              Math.max(700, 500 + (Math.abs(d) / vh()) * 400),
                          );
            motion.foldQuiet = t0 + D + 300;
            (function step(now) {
                var k = Math.min(1, (now - t0) / D),
                    e =
                        k < 0.5
                            ? 4 * k * k * k
                            : 1 - Math.pow(-2 * k + 2, 3) / 2;
                scrollTo({ top: y0 + d * e, behavior: "instant" });
                if (k < 1) requestAnimationFrame(step);
                else if (done) done();
                else {
                    busy = false;
                    draining = true;
                    endedAt = performance.now();
                    dispatchEvent(new Event("foldstop"));
                }
            })(t0);
        }
        function jump(to, last) {
            motion.storyAtStart = true;
            dispatchEvent(new Event("scroll"));
            glide(Math.round(last), function () {
                scrollTo({ top: to, behavior: "instant" });
                motion.storyAtStart = false;
                dispatchEvent(new Event("scroll"));
                busy = false;
                draining = true;
                endedAt = performance.now();
                motion.foldQuiet = endedAt + 500;
                dispatchEvent(new Event("foldstop"));
            });
        }
        function move(dir, e) {
            var y = scrollY;
            if (inZone(y, dir)) return false;
            var list = stops(),
                to;
            if (dir > 0)
                to = list.filter(function (s) {
                    return s > y + 40;
                })[0];
            else {
                var st = zones().filter(function (r) {
                    return r[2];
                })[0];
                if (st)
                    list = list.filter(function (s) {
                        return Math.abs(s - Math.round(st[1])) > 40;
                    });
                var lim = st && y > st[0] + 2 && y <= st[1] + 2 ? st[0] : y;
                if (motion.heroEnd && !mobile) {
                    var he = Math.round(motion.heroEnd());
                    list = [0].concat(
                        list.filter(function (s) {
                            return Math.abs(s - he) > 40;
                        }),
                    );
                }
                to = list
                    .filter(function (s) {
                        return s < lim - 40;
                    })
                    .pop();
            }
            if (to === undefined) return false;
            e.preventDefault();
            var sz =
                dir < 0 &&
                zones().filter(function (r) {
                    return r[2];
                })[0];
            if (sz && Math.abs(to - sz[0]) < 3 && y > sz[1] + 2)
                jump(to, sz[1]);
            else if (
                dir > 0 &&
                motion.heroEnd &&
                Math.abs(to - Math.round(motion.heroEnd())) < 3
            )
                glide(
                    to,
                    null,
                    mobile ? 800 : Math.max(900, (1700 * (to - y)) / (to || 1)),
                );
            else glide(to);
            return true;
        }
        listen(
            window,
            "wheel",
            function (e) {
                if (
                    e.ctrlKey ||
                    Math.abs(e.deltaX) > Math.abs(e.deltaY) ||
                    !e.deltaY
                )
                    return;
                var now = performance.now(),
                    gap = now - lastWheel,
                    abs = Math.abs(e.deltaY),
                    lastAbsPrev = lastAbs;
                lastWheel = now;
                lastAbs = abs;
                if (e.defaultPrevented) {
                    if (draining) endedAt = Math.max(endedAt, now - 250);
                    return;
                }
                if (busy) {
                    e.preventDefault();
                    return;
                }
                var since = now - endedAt,
                    tail =
                        since < 250 ||
                        (abs < lastAbsPrev && gap < 500) ||
                        (abs <= lastAbsPrev + 4 && abs < 40 && gap < 300) ||
                        (abs < 10 &&
                            abs <= lastAbsPrev + 4 &&
                            (!mobile || gap < 300));
                if (draining && tail) {
                    e.preventDefault();
                    motion.foldQuiet = now + 300;
                    return;
                }
                draining = false;
                move(e.deltaY > 0 ? 1 : -1, e);
            },
            { passive: false },
        );
        if (mobile) {
            var touchX = 0,
                touchY = 0,
                touchUsed = false,
                touchEnabled = false;
            listen(
                window,
                "touchstart",
                function (e) {
                    touchEnabled =
                        e.touches.length === 1 &&
                        !e.target.closest(
                            "input, textarea, select, [contenteditable]",
                        );
                    touchUsed = false;
                    if (!touchEnabled) return;
                    touchX = e.touches[0].clientX;
                    touchY = e.touches[0].clientY;
                },
                { passive: true },
            );
            listen(
                window,
                "touchmove",
                function (e) {
                    if (!touchEnabled || e.touches.length !== 1) return;
                    var dx = touchX - e.touches[0].clientX,
                        dy = touchY - e.touches[0].clientY;
                    if (!touchUsed && Math.abs(dy) < Math.abs(dx)) return;
                    var blocked = e.defaultPrevented;
                    e.preventDefault();
                    if (Math.abs(dy) < 18) return;
                    if (touchUsed) return;
                    touchUsed = true;
                    if (busy || blocked) return;
                    draining = false;
                    move(dy > 0 ? 1 : -1, e);
                },
                { passive: false },
            );
        }
        listen(window, "keydown", function (e) {
            if (
                e.defaultPrevented ||
                e.altKey ||
                e.ctrlKey ||
                e.metaKey ||
                e.target.closest(
                    "input, textarea, select, button, a, summary, [contenteditable]",
                )
            )
                return;
            var dir =
                e.key === "PageDown" ||
                (e.key === " " && !e.shiftKey) ||
                (mobile && e.key === "ArrowDown")
                    ? 1
                    : e.key === "PageUp" ||
                        (e.key === " " && e.shiftKey) ||
                        (mobile && e.key === "ArrowUp")
                      ? -1
                      : 0;
            if (!dir) return;
            if (busy) {
                e.preventDefault();
                return;
            }
            move(dir, e);
        });
    })();
    return () => {
        active = false;
        controller.abort();
        frames.forEach((id) => window.cancelAnimationFrame(id));
        timers.forEach((id) => window.clearTimeout(id));
        intervals.forEach((id) => window.clearInterval(id));
        observers.forEach((observer) => observer.disconnect());
        root.getAnimations({ subtree: true }).forEach((animation) => {
            animation.onfinish = null;
            animation.cancel();
        });
        root.querySelectorAll(":scope > .dotlamp").forEach((element) =>
            element.remove(),
        );
        attributes.forEach(([element, saved]) => {
            saved.forEach(([name, value]) => {
                if (value === null) element.removeAttribute(name);
                else element.setAttribute(name, value);
            });
        });
        htmlClasses.forEach(([name, present]) =>
            html.classList.toggle(name, present),
        );
        bodyClasses.forEach(([name, present]) =>
            body.classList.toggle(name, present),
        );
        html.style.zoom = zoom;
        if (zoomFactor) html.style.setProperty("--zf", zoomFactor);
        else html.style.removeProperty("--zf");
        if (scrollBehavior === null)
            html.removeAttribute("data-scroll-behavior");
        else html.setAttribute("data-scroll-behavior", scrollBehavior);
    };
}
