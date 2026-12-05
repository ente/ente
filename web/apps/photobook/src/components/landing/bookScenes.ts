const hingeProfile = [
    { x: -0.5, depth: 0 },
    { x: -0.34, depth: 0 },
    { x: -0.22, depth: 0.55 },
    { x: 0.22, depth: 0.55 },
    { x: 0.34, depth: 0 },
    { x: 0.5, depth: 0 },
];
const heroHingeShadowPath = `M-1.5 0 ${hingeProfile
    .map(({ x, depth }) => `L${x} ${depth}`)
    .join(" ")} L1.5 0`;
const heroCoverHinge = hingeProfile
    .slice(0, -1)
    .map((point, index) => {
        const next = hingeProfile[index + 1]!;
        const dx = next.x - point.x;
        const dz = next.depth - point.depth;
        const angle = Math.atan2(dz, dx);
        const previous = hingeProfile[index - 1];
        const following = hingeProfile[index + 2];
        const before = previous
            ? Math.atan2(point.depth - previous.depth, point.x - previous.x)
            : 0;
        const after = following
            ? Math.atan2(following.depth - next.depth, following.x - next.x)
            : 0;
        const shade = Math.round(
            229 - Math.abs(Math.sin(angle)) * 30 + Math.sin(angle) * 6,
        );
        return `<i class="cover-curve" style="--hx:${point.x.toFixed(5)};--hz:${point.depth.toFixed(5)};--hw:${Math.hypot(dx, dz).toFixed(5)};--ha:${((angle * 180) / Math.PI).toFixed(3)}deg;--hs:${Math.tan((angle - before) / 2).toFixed(5)};--he:${Math.tan((angle - after) / 2).toFixed(5)};--hc:rgb(${shade + 8} ${shade + 3} ${shade - 8})"></i>`;
    })
    .join("");

export const bookScenes = {
    hero: `
            <div class="book">
                <svg class="hinge-shadow" viewBox="-1.5 -0.5 3 3" aria-hidden="true">
                    <defs>
                        <filter id="hero-hinge-cast" x="-50%" y="-100%" width="200%" height="500%">
                            <feGaussianBlur stdDeviation="0.18 0.35" />
                            <feOffset dy="0.25" />
                        </filter>
                        <filter id="hero-hinge-contact" x="-50%" y="-100%" width="200%" height="300%">
                            <feGaussianBlur stdDeviation="0.05" />
                        </filter>
                        <filter id="hero-hinge-ambient" x="-50%" y="-100%" width="200%" height="300%">
                            <feGaussianBlur stdDeviation="0.16" />
                        </filter>
                    </defs>
                    <path d="${heroHingeShadowPath}" fill="none" stroke="#000" stroke-width="0.6" stroke-opacity="0.22" filter="url(#hero-hinge-cast)" />
                    <path d="${heroHingeShadowPath}" fill="none" stroke="#000" stroke-width="0.28" stroke-opacity="0.18" filter="url(#hero-hinge-ambient)" />
                    <path d="${heroHingeShadowPath}" fill="none" stroke="#000" stroke-width="0.13" stroke-opacity="0.3" filter="url(#hero-hinge-contact)" />
                </svg>
                <div class="cover-board l"></div>
                <div class="cover-board r"></div>
                ${heroCoverHinge}
                <div class="pg l"></div>
                <div class="pg r"></div>
            </div>
            <figure class="print" data-order="1" style="--pp:0;--sx:.11905;--sy:.11905;--sw:.3787;--sh:.7619;--x:.1062;--y:.3769;--qx:-.09;--qy:.24;--dw:clamp(125px,min(calc(12.9vw / var(--zf, 1)),calc(19.2svh / var(--zf, 1))),218px);--dwm:30vw;--r:-12.5"><img src="/landing/img/hero/vertical.avif" alt=""></figure>
            <figure class="print sel" data-order="0" style="--pp:0;--sx:.50226;--sy:.50226;--sw:.3787;--sh:.3787;--x:.7416;--y:.80;--qx:1.08;--qy:.75;--dw:clamp(120px,min(calc(12.3vw / var(--zf, 1)),calc(18.6svh / var(--zf, 1))),208px);--dwm:30vw;--r:-12"><img src="/landing/img/hero/1.avif" alt=""></figure>
            <figure class="print" data-order="2" style="--pp:0;--sx:.50226;--sy:.11905;--sw:.3787;--sh:.3787;--x:.2486;--y:.85;--qx:-.04;--qy:.72;--dw:clamp(120px,min(calc(12.3vw / var(--zf, 1)),calc(18.6svh / var(--zf, 1))),208px);--dwm:30vw;--r:9"><img src="/landing/img/hero/3.avif" alt=""></figure>
            <figure class="print" data-order="3" style="--pp:1;--sx:.11905;--sy:.11905;--sw:.7619;--sh:.7619;--x:.8874;--y:.2553;--qx:1.10;--qy:.18;--dw:clamp(182px,min(calc(18.9vw / var(--zf, 1)),calc(28.2svh / var(--zf, 1))),322px);--dwm:38vw;--r:8"><img src="/landing/img/hero/2.avif" alt=""></figure>
        `,
    steps: `<div class="pg3 l"></div><div class="pg3 r"></div><div class="leaf3"></div>`,
    spread1: `<div class="leaf l"><div class="ph" style="--x:11.905;--y:11.905;--w:37.870;--h:76.190"><img src="/landing/img/pricing/forest-trail.avif" alt="" loading="lazy"></div><div class="ph" style="--x:50.226;--y:11.905;--w:37.870;--h:76.190"><img src="/landing/img/pricing/forest-stream.avif" alt="" loading="lazy"></div><div class="lcap">On the trail</div></div><div class="leaf r"><div class="ph" style="--x:11.905;--y:11.905;--w:76.190;--h:76.190"><img src="/landing/img/pricing/trail-portrait.avif" alt="" loading="lazy"></div></div>`,
};
