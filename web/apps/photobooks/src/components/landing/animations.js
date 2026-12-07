import { getVariantPreview } from "@/lib/layouts";

export function initializeLandingAnimations(root, bookScenes) {
    [
        [".bookstage", bookScenes.hero],
        [".steps .book3", bookScenes.steps],
        [".mobile-hero-book .book3", bookScenes.steps],
    ].forEach(([selector, markup]) => {
        root.querySelector(selector).innerHTML = markup;
    });
    let active = true;
    const controller = new AbortController();
    const frames = new Set();
    const timers = new Set();
    const intervals = new Set();
    const observers = [];
    const motion = { ZF: 1 };
    const mobileHero = matchMedia("(max-width: 900px)").matches;
    const bookTimingScale = mobileHero ? 0.75 : 1;
    const html = document.documentElement;
    const body = document.body;
    const scrollBehavior = html.getAttribute("data-scroll-behavior");
    html.setAttribute("data-scroll-behavior", "smooth");
    const htmlClasses = ["anim", "rv-js"].map((name) => [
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
    if (!mobileHero && !matchMedia("(prefers-reduced-motion: reduce)").matches)
        html.classList.add("anim");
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
    function bendTurn(strips, from, to, D, E, P, B, nativeBackfaces = false) {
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
            if (nativeBackfaces) b.style.visibility = "visible";
            else {
                f.animate(frontFirst ? show : hide, o);
                b.animate(frontFirst ? hide : show, o);
            }
            f.lastElementChild.animate(sf, o);
            b.lastElementChild.animate(sb, o);
            last = s.animate(tf, o);
        });
        return last.finished.catch((error) => {
            if (active) throw error;
        });
    }
    const simpleBooks = [".steps"];
    if (mobileHero) simpleBooks.push(".mobile-hero-book");
    simpleBooks.forEach((selector) => {
        var sec = root.querySelector(selector);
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
            split: [
                [M, M, H, C],
                [M + H + G, M, H, H],
                [M + H + G, M + H + G, H, H],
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
        if (selector === ".mobile-hero-book")
            spreads.unshift([
                [
                    "split",
                    [
                        "/landing/img/hero/3.avif",
                        "/landing/img/hero/family.avif",
                        "/landing/img/hero/1.avif",
                    ],
                ],
                ["one", ["/landing/img/hero/2.avif"]],
            ]);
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
    });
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
    (function () {
        if (mobileHero) return;
        var box = root.querySelector(".opener");
        if (!box) return;
        var hero = box.querySelector(".hero"),
            background = box.querySelector(".opener-bg"),
            run = box.querySelector(".bookrun"),
            pin = box.querySelector(".bookpin"),
            stage = box.querySelector(".bookstage");
        var anim = html.classList.contains("anim");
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
        function centerBook() {
            var sr = zr(stage);
            var bookBounds = Array.from(
                stage.querySelectorAll(".pg, .cover-board, .cover-curve"),
                zr,
            );
            var bookTop = Math.min(...bookBounds.map((r) => r.top)),
                bookBottom = Math.max(
                    ...bookBounds.map((r) => r.top + r.height),
                );
            stage.style.translate =
                "0 " +
                (sr.top + pin.offsetHeight / 2 - (bookTop + bookBottom) / 2) +
                "px";
        }
        function measure() {
            tilt = num(getComputedStyle(box), "--tilt");
            if (isNaN(tilt)) tilt = 26;
            centerBook();
            var z = motion.ZF || 1;
            var hr = zr(hero),
                rr = zr(run),
                sr = zr(stage);
            var heroTop = hr.top + scrollY / z,
                runTop = rr.top + scrollY / z;
            var centeredAt = runTop + (pin.offsetHeight - innerHeight / z) / 2;
            from = centeredAt * 0.2;
            span = Math.max(1, centeredAt - from);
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
                border = 6;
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
                d.T = (0.3 + 0.2 * (1 - d.e)) * (d.order === 3 ? 1.25 : 1);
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
                green = anim ? clamp(sy / (from + span * 0.09)) : 1,
                all = true,
                moving = false;
            data.forEach(function (d) {
                d.dy =
                    Math.max(d.minY, d.deskY - DRIFT * sy) -
                    (stageY + d.t + d.h / 2);
                var es = anim
                    ? ease(
                          Math.min(
                              1,
                              Math.max(
                                  0,
                                  (p - d.order * 0.09) /
                                      (d.order === 3 ? 0.55 : 0.45),
                              ),
                          ),
                      )
                    : 1;
                stickTick(d, es, now, dt);
                green += clamp(d.e) / (1 + d.lf);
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
            background.style.opacity = clamp(
                (green / (data.length + 1) - 0.2) / 0.8,
            ).toFixed(4);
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
        listen(window, "resize", function () {
            measure();
            onScroll();
            p = target;
            tick();
        });
        if (anim) listen(window, "scroll", onScroll, { passive: true });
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
    (function () {
        var cv = root.querySelector(".sky .lvc"),
            sky = root.querySelector(".sky"),
            foot = root.querySelector("#footer");
        if (!cv || !cv.getContext) return;
        var ctx = cv.getContext("2d"),
            still =
                mobileHero ||
                matchMedia("(prefers-reduced-motion: reduce)").matches;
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
        if (mobileHero) return;
        var stage = root.querySelector(".opener .bookstage");
        if (!stage || !html.matches(".anim")) {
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
            mobileHero ||
            matchMedia("(prefers-reduced-motion: reduce)").matches
        )
            return;
        const stage = root.querySelector(".opener .bookstage");
        const book = stage.querySelector(".book");
        const left = book.querySelector(".pg.l");
        const right = book.querySelector(".pg.r");
        const prints = Array.from(stage.querySelectorAll(".print"));
        const original = [0, 1].map((side) =>
            prints
                .filter(
                    (print) => +print.style.getPropertyValue("--pp") === side,
                )
                .map((print) =>
                    ph(
                        ...["--sx", "--sy", "--sw", "--sh"].map(
                            (key) =>
                                parseFloat(print.style.getPropertyValue(key)) *
                                100,
                        ),
                        print.querySelector("img").getAttribute("src"),
                    ),
                )
                .join(""),
        );
        function page(layout, photos) {
            return getVariantPreview(layout)
                .map(({ x, y, width, height }, i) =>
                    ph(
                        x,
                        y,
                        width,
                        height,
                        "/landing/img/hero/" + photos[i] + ".avif",
                    ),
                )
                .join("");
        }
        const spreads = [
            original,
            [
                page("2-side", ["forest-canopy", "rocky-stream"]),
                page("1-padded", ["forest-waterfall"]),
            ],
            [
                page("4-staggered", [
                    "meadow-flock",
                    "old-forest",
                    "trail-break",
                    "meadow-rest",
                ]),
                page("1-padded", ["golden-camp"]),
            ],
            [
                page("3-top1-bot2", [
                    "summit-range",
                    "summit-laugh",
                    "mountain-valley",
                ]),
                page("2-stacked", ["mountain-mules", "ridge-hikers"]),
            ],
            [
                page("1-full", ["evening-ridges"]),
                page("1-padded", ["dusk-valley"]),
            ],
        ];
        const casts = ["l", "r"].map((side) => {
            const cast = document.createElement("i");
            cast.className = "cast " + side;
            book.appendChild(cast);
            return cast;
        });
        let onScreen = false;
        let full = false;
        let busy = false;
        let index = 0;
        let timer = 0;
        let generation = 0;
        let readyAt = Infinity;
        function schedule(delay = 0) {
            clearTimeout(timer);
            if (
                !full ||
                !onScreen ||
                document.hidden ||
                busy ||
                !Number.isFinite(readyAt)
            )
                return;
            timer = setTimeout(
                flip,
                Math.max(delay, readyAt - performance.now()),
            );
        }
        async function leaf(from, to, duration, order, run) {
            if (!active || run !== generation) return;
            const forward = to > from;
            const turn = document.createElement("div");
            turn.className = "turn";
            turn.setAttribute("aria-hidden", "true");
            turn.style.zIndex = 50 - order;
            const strips = paperLeaf(
                turn,
                forward ? spreads[from][1] : spreads[to][1],
                forward ? spreads[to][0] : spreads[from][0],
                12,
            );
            book.appendChild(turn);
            if (forward) right.innerHTML = spreads[to][1];
            else left.innerHTML = spreads[to][0];
            const off = casts[forward ? 1 : 0];
            const on = casts[forward ? 0 : 1];
            off.animate(
                [
                    { opacity: 0 },
                    { opacity: 0.65, offset: 0.18 },
                    { opacity: 0, offset: 0.5 },
                    { opacity: 0 },
                ],
                { duration, easing: "linear" },
            );
            on.animate(
                [
                    { opacity: 0 },
                    { opacity: 0, offset: 0.5 },
                    { opacity: 0.65, offset: 0.86 },
                    { opacity: 0 },
                ],
                { duration, easing: "linear" },
            );
            setTimeout(() => {
                turn.style.zIndex = 50 + order;
            }, duration / 2);
            try {
                await bendTurn(
                    strips,
                    forward ? 0 : -180,
                    forward ? -180 : 0,
                    duration,
                    "cubic-bezier(.65, 0, .35, 1)",
                    "",
                    30,
                    true,
                );
            } catch (error) {
                if (active && run === generation) throw error;
            }
            if (!active || run !== generation) return;
            if (forward) left.innerHTML = spreads[to][0];
            else right.innerHTML = spreads[to][1];
            turn.remove();
        }
        async function flip() {
            busy = true;
            const run = generation;
            if (!stage.classList.contains("reading")) {
                left.innerHTML = original[0];
                right.innerHTML = original[1];
                stage.classList.add("reading");
            }
            if (index < spreads.length - 1) {
                await leaf(index, index + 1, 1200 * bookTimingScale, 0, run);
                if (run === generation) index++;
            } else {
                await Promise.all(
                    Array.from({ length: index }, (_, order) =>
                        new Promise((resolve) => {
                            setTimeout(resolve, order * 150 * bookTimingScale);
                        }).then(() =>
                            leaf(
                                index - order,
                                index - order - 1,
                                850 * bookTimingScale,
                                order,
                                run,
                            ),
                        ),
                    ),
                );
                if (run === generation) index = 0;
            }
            if (!active || run !== generation) return;
            busy = false;
            schedule(index === 0 ? 1800 : 1400);
        }
        function check() {
            const next = stage.classList.contains("full");
            if (next === full) return;
            full = next;
            if (full) {
                readyAt = performance.now() + 450 + 500;
                schedule();
            } else {
                clearTimeout(timer);
                readyAt = Infinity;
                generation++;
                busy = false;
                index = 0;
                book.getAnimations({ subtree: true }).forEach((animation) =>
                    animation.cancel(),
                );
                book.querySelectorAll(".turn").forEach((turn) => turn.remove());
                left.replaceChildren();
                right.replaceChildren();
                stage.classList.remove("reading");
            }
        }
        new MutationObserver(check).observe(stage, {
            attributes: true,
            attributeFilter: ["class"],
        });
        const preload = new IntersectionObserver(
            (entries) => {
                if (!entries[0].isIntersecting) return;
                preload.disconnect();
                spreads
                    .slice(1)
                    .flat()
                    .forEach((markup) => {
                        for (const [, src] of markup.matchAll(
                            /src="([^"]+)"/g,
                        )) {
                            const image = new Image();
                            image.src = src;
                            image.decode().catch(() => undefined);
                        }
                    });
            },
            { rootMargin: "600px 0px" },
        );
        preload.observe(stage);
        new IntersectionObserver(
            (entries) => {
                onScreen =
                    entries[0].isIntersecting &&
                    entries[0].intersectionRatio >= 0.5;
                schedule();
            },
            { threshold: [0, 0.5] },
        ).observe(stage);
        listen(document, "visibilitychange", () => schedule());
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
