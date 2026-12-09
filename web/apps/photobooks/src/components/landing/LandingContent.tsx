import { useCurrency } from "@/context/currency";
import {
    getVariantPreview,
    getVariantsForCount,
    type SlotPosition,
} from "@/lib/layouts";
import { currencySymbol } from "@/lib/pricing";
import { PRINT_BINDING_PRICES } from "@/lib/printProducts";
import { EnteLogo } from "ente-base/components/EnteLogo";
import { useId, useState, type CSSProperties, type ReactNode } from "react";
import LandingImportControls from "./LandingImportControls";
import { bookScenes } from "./bookScenes";

const galleryRows = [
    [
        "group-cover",
        "beach-map",
        "page-detail",
        "family-spread",
        "printed-spine",
        "travel-spread",
    ],
    [
        "friends-spread",
        "held-cover",
        "coastal-spread",
        "page-edges",
        "layflat-detail",
    ],
];

const layoutDemoPhotos = [2, 3, 4, 5];
const mobileLayouts = getVariantsForCount(layoutDemoPhotos.length)
    .slice(0, 4)
    .map(({ key }) => ({ key, slots: getVariantPreview(key) }));
const mobilePhotoStyles = layoutDemoPhotos.map(
    (_, photoIndex) =>
        Object.fromEntries(
            mobileLayouts.flatMap(({ slots }, layoutIndex) =>
                (["x", "y", "width", "height"] as const).map((property) => [
                    `--layout-${layoutIndex}-${property}`,
                    `${slots[photoIndex]![property].toFixed(4)}%`,
                ]),
            ),
        ) as CSSProperties,
);

function LayoutPreview({ slots }: { slots: SlotPosition[] }) {
    return (
        <svg viewBox="0 0 100 100">
            {slots.map((slot, i) => (
                <rect
                    key={i}
                    x={slot.x + 2}
                    y={slot.y + 2}
                    width={slot.width - 4}
                    height={slot.height - 4}
                    rx="2"
                />
            ))}
        </svg>
    );
}

function FAQCard({
    question,
    children,
}: {
    question: string;
    children: ReactNode;
}) {
    const [expanded, setExpanded] = useState(false);
    const answerId = useId();

    return (
        <article className="faq-card" data-expanded={expanded}>
            <h3>
                <span className="faq-question">{question}</span>
                <button
                    type="button"
                    className="faq-toggle"
                    aria-expanded={expanded}
                    aria-controls={answerId}
                    onClick={() => setExpanded(!expanded)}
                >
                    {question}
                    <svg
                        width="24"
                        height="24"
                        viewBox="0 0 24 24"
                        fill="none"
                        stroke="currentColor"
                        strokeWidth="2"
                        strokeLinecap="round"
                        aria-hidden="true"
                    >
                        <path d="M5 12h14" />
                        {!expanded && <path d="M12 5v14" />}
                    </svg>
                </button>
            </h3>
            <p id={answerId} className="faq-answer">
                {children}
            </p>
        </article>
    );
}

export default function LandingContent() {
    const currency = useCurrency();
    const price = `${currencySymbol[currency]}${PRINT_BINDING_PRICES.Layflat}`;
    return (
        <>
            <nav className="on-green">
                <div className="wrap">
                    <a className="brand" href="#">
                        <img src="/ente-branding.svg" alt="ente" />
                        <span className="green-bg">photobooks</span>
                    </a>
                </div>
            </nav>

            <div className="opener">
                <div className="opener-bg green-bg" aria-hidden="true" />
                <header className="hero">
                    <div className="copy">
                        <h1>
                            <span className="ln">
                                <span className="w">Your</span>{" "}
                                <span className="w">favorite</span>
                                <br className="mobile-break" />{" "}
                                <span className="w">moments,</span>
                            </span>{" "}
                            <span className="ln">
                                <span className="w">in</span>{" "}
                                <span className="w">a</span>
                                <br className="mobile-break" />{" "}
                                <span className="w bookw green-bg">
                                    book
                                    <svg
                                        viewBox="0 0 160 20"
                                        preserveAspectRatio="none"
                                        aria-hidden="true"
                                    >
                                        <path
                                            pathLength="1"
                                            d="M4 14 C 40 6, 96 3, 156 9"
                                        />
                                    </svg>
                                </span>
                            </span>
                        </h1>
                        <div className="start">
                            <LandingImportControls />
                        </div>
                    </div>
                </header>
                <div className="bookrun">
                    <div className="bookpin">
                        <div
                            className="bookstage"
                            dangerouslySetInnerHTML={{
                                __html: bookScenes.hero,
                            }}
                        />
                    </div>
                </div>
                <div className="mobile-hero-book s3" aria-hidden="true">
                    <div className="stage3">
                        <div
                            className="book3"
                            dangerouslySetInnerHTML={{
                                __html: bookScenes.steps,
                            }}
                        />
                    </div>
                </div>
            </div>

            <section
                className="looks"
                id="looks"
                aria-labelledby="looks-heading"
            >
                <div className="wrap">
                    <h2 id="looks-heading">How it looks</h2>
                </div>
                <div className="looks-gallery" aria-hidden="true">
                    {galleryRows.map((photos, row) => (
                        <div className="looks-row" key={row}>
                            <div className="looks-track">
                                {[0, 1].map((copy) => (
                                    <div className="looks-group" key={copy}>
                                        {photos.map((photo, card) => (
                                            <div
                                                className="looks-photo"
                                                key={card}
                                            >
                                                <img
                                                    src={`/landing/img/gallery/${photo}.avif`}
                                                    alt=""
                                                    decoding="async"
                                                />
                                            </div>
                                        ))}
                                    </div>
                                ))}
                            </div>
                        </div>
                    ))}
                </div>
            </section>

            <section className="pricing" id="pricing">
                <div className="wrap">
                    <h2>Pricing</h2>
                    <div className="offer green-bg">
                        <div className="vis pricing-cover" aria-hidden="true">
                            <div className="pricing-book">
                                <div className="pricing-book-back" />
                                <div className="pricing-book-pages" />
                                <div className="pricing-book-spine">
                                    <span>Himalaya Hike &apos;26</span>
                                </div>
                                <div className="pricing-book-front">
                                    <img
                                        src="/landing/img/pricing/summit-family.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                            </div>
                        </div>
                        <div className="odet">
                            <p className="price">
                                {price.slice(0, -1)}
                                <span className="n9">
                                    {price.slice(-1)}
                                    <svg
                                        className="kn kb"
                                        viewBox="0 0 1000 860"
                                        aria-hidden="true"
                                    >
                                        <path d="M340 350C302 362 300 404 352 414C440 428 560 432 610 410" />
                                    </svg>
                                    <svg
                                        className="kn kf"
                                        viewBox="0 0 1000 860"
                                        aria-hidden="true"
                                    >
                                        <path d="M610 410C596 336 478 312 340 350" />
                                    </svg>
                                    <span className="pr-hang">
                                        <span className="pr-tag">
                                            <svg
                                                className="pr-card"
                                                viewBox="0 0 1620 500"
                                                aria-hidden="true"
                                            >
                                                <path
                                                    className="pr-paper"
                                                    fillRule="evenodd"
                                                    d="M242 0H1570Q1620 0 1620 50V450Q1620 500 1570 500H242Q220 500 200 488L20 372Q0 360 0 336V164Q0 140 20 128L200 12Q220 0 242 0ZM152 250A35 35 0 1 0 82 250A35 35 0 1 0 152 250Z"
                                                />
                                                <circle
                                                    className="pr-ring"
                                                    cx="117"
                                                    cy="250"
                                                    r="52"
                                                />
                                            </svg>
                                            <span className="pr-free">
                                                free shipping!
                                            </span>
                                        </span>
                                        <svg
                                            className="pr-cord"
                                            viewBox="0 0 1000 1000"
                                            aria-hidden="true"
                                        >
                                            <path d="M0 0C6 50 30 110 50 160" />
                                        </svg>
                                    </span>
                                </span>
                            </p>
                            <h3>Hardcover Premium</h3>
                            <ul>
                                <li>Layflat binding</li>
                                <li>Gloss-coated 190 GSM paper</li>
                                <li>8.3 × 8.3” (210 × 210 mm)</li>
                                <li>Up to 100 pages</li>
                            </ul>
                            <button
                                className="btn"
                                type="button"
                                onClick={() =>
                                    window.scrollTo({
                                        top: 0,
                                        behavior: "smooth",
                                    })
                                }
                            >
                                Make your book
                                <svg
                                    className="heart"
                                    viewBox="0 0 24 24"
                                    aria-hidden="true"
                                >
                                    <path d="M12 21s-7.5-4.6-9.6-9.2C.9 8.4 2.9 4.5 6.6 4.5c2.1 0 3.6 1.2 5.4 3.1 1.8-1.9 3.3-3.1 5.4-3.1 3.7 0 5.7 3.9 4.2 7.3C19.5 16.4 12 21 12 21z" />
                                </svg>
                            </button>
                        </div>
                    </div>
                </div>
            </section>

            <section className="steps" id="how">
                <div className="wrap">
                    <h2>How it works</h2>
                    <ol className="sgrid">
                        <li className="step s1">
                            <div className="step-panel">
                                <div className="vis" aria-hidden="true">
                                    <div className="field">
                                        <span className="typed">
                                            https://albums.ente.com/?t=XPA3DE38DR#4VNWGZNbmJP
                                        </span>
                                        <span className="go green-bg">
                                            Start
                                        </span>
                                    </div>
                                    <div className="tiles">
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "0" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/5.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "1" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/1.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "2" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/vertical-1.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "3" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/3.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "4" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/6.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                        <span
                                            className="tile"
                                            style={
                                                { "--i": "5" } as CSSProperties
                                            }
                                        >
                                            <img
                                                src="/landing/img/how-it-works/vertical-2.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </span>
                                    </div>
                                    <div className="cur">
                                        <svg viewBox="0 0 24 24">
                                            <path
                                                d="M3.6 3.6 20.6 9.7 13.9 13 9.8 20.2z"
                                                fill="#fff"
                                                stroke="#fff"
                                                strokeWidth="5"
                                                strokeLinejoin="round"
                                            ></path>
                                            <path
                                                className="ink"
                                                d="M3.6 3.6 20.6 9.7 13.9 13 9.8 20.2z"
                                                strokeWidth="2.8"
                                                strokeLinejoin="round"
                                            ></path>
                                        </svg>
                                        <b>You</b>
                                    </div>
                                </div>
                                <p className="lead">
                                    <strong>Add your photos.</strong> Choose
                                    photos from your device or paste an Ente
                                    album link.
                                </p>
                            </div>
                        </li>
                        <li className="step s2">
                            <div className="step-panel">
                                <div className="vis" aria-hidden="true">
                                    <div className="book2">
                                        <div className="pg2 l">
                                            <div className="sl l1">
                                                <img
                                                    src="/landing/img/how-it-works/1.avif"
                                                    alt=""
                                                    loading="lazy"
                                                />
                                            </div>
                                        </div>
                                        <div className="pg2 r">
                                            <div className="hole"></div>
                                            {layoutDemoPhotos.map(
                                                (photo, i) => (
                                                    <div
                                                        className={`sl r${i + 1}`}
                                                        style={
                                                            mobilePhotoStyles[i]
                                                        }
                                                        key={photo}
                                                    >
                                                        <img
                                                            src={`/landing/img/how-it-works/${photo}.avif`}
                                                            alt=""
                                                            loading="lazy"
                                                        />
                                                    </div>
                                                ),
                                            )}
                                        </div>
                                    </div>
                                    <div className="bar mobile-layouts">
                                        {mobileLayouts.map(
                                            ({ key, slots }, i) => (
                                                <i
                                                    className="ic"
                                                    key={key}
                                                    data-layout={key}
                                                    style={
                                                        {
                                                            "--layout-index": i,
                                                        } as CSSProperties
                                                    }
                                                >
                                                    <LayoutPreview
                                                        slots={slots}
                                                    />
                                                </i>
                                            ),
                                        )}
                                    </div>
                                    <div className="drag">
                                        <img
                                            src="/landing/img/how-it-works/5.avif"
                                            alt=""
                                        />
                                    </div>
                                    <div className="cur">
                                        <svg viewBox="0 0 24 24">
                                            <path
                                                d="M3.6 3.6 20.6 9.7 13.9 13 9.8 20.2z"
                                                fill="#fff"
                                                stroke="#fff"
                                                strokeWidth="5"
                                                strokeLinejoin="round"
                                            ></path>
                                            <path
                                                className="ink"
                                                d="M3.6 3.6 20.6 9.7 13.9 13 9.8 20.2z"
                                                strokeWidth="2.8"
                                                strokeLinejoin="round"
                                            ></path>
                                        </svg>
                                        <b>You</b>
                                    </div>
                                </div>
                                <p className="lead">
                                    <strong>Make it yours.</strong> We
                                    auto-arrange your photos. Tweak layouts and
                                    add text on desktop.
                                </p>
                            </div>
                        </li>
                        <li className="step s3">
                            <div className="step-panel">
                                <div className="vis" aria-hidden="true">
                                    <div className="stage3">
                                        <div
                                            className="book3"
                                            dangerouslySetInnerHTML={{
                                                __html: bookScenes.steps,
                                            }}
                                        />
                                    </div>
                                </div>
                                <p className="lead">
                                    <strong>Preview and order.</strong> Look
                                    through your finished book, then place your
                                    order.
                                </p>
                            </div>
                        </li>
                    </ol>
                </div>
            </section>

            <section className="faq" id="faq">
                <div className="wrap">
                    <h2>Questions?</h2>
                    <div className="faq-grid">
                        <FAQCard question="What about my privacy?">
                            Your book is created in your browser using only the
                            photos you choose, then shared for printing. Copies
                            are deleted 45 days after shipping, or after 7 days
                            if you don’t complete checkout.
                        </FAQCard>
                        <FAQCard question="Can I customize my photobook?">
                            Yes! Rearrange photos, change layouts and edit text
                            on desktop. Your draft is saved in the same browser
                            on the same device, so you can finish it later.
                        </FAQCard>
                        <FAQCard question="When will my photobook arrive?">
                            Printing usually takes 4–6 days, plus shipping time,
                            which varies by destination. We’ll email you when
                            your book ships.
                        </FAQCard>
                        <FAQCard question="Do I need an Ente account?">
                            No. You can upload photos directly from your device,
                            or paste an Ente album link. No sign-up needed.
                        </FAQCard>
                        <FAQCard question="Will I need to pay customs fees?">
                            Shipping is free. Customs fees generally aren’t
                            expected for US and EU deliveries. Any applicable
                            customs duties or import taxes are paid separately
                            by the recipient.
                        </FAQCard>
                        <FAQCard question="I still have questions">
                            Email us at{" "}
                            <a href="mailto:support@ente.com">
                                support@ente.com
                            </a>
                            . We’re happy to help!
                        </FAQCard>
                    </div>
                </div>
            </section>

            <div className="closing">
                <section
                    className="closing-cta"
                    aria-labelledby="closing-cta-heading"
                >
                    <div className="closing-photos" aria-hidden="true">
                        <img
                            src="/landing/img/hero/summit-range.avif"
                            alt=""
                            width={1800}
                            height={895}
                            loading="lazy"
                            draggable={false}
                        />
                        <img
                            src="/landing/img/hero/family.avif"
                            alt=""
                            width={448}
                            height={448}
                            loading="lazy"
                            draggable={false}
                        />
                    </div>
                    <div
                        className="closing-photos closing-photos-bottom"
                        aria-hidden="true"
                    >
                        <img
                            src="/landing/img/hero/1.avif"
                            alt=""
                            width={448}
                            height={448}
                            loading="lazy"
                            draggable={false}
                        />
                        <img
                            src="/landing/img/hero/forest-waterfall.avif"
                            alt=""
                            width={1800}
                            height={1800}
                            loading="lazy"
                            draggable={false}
                        />
                    </div>
                    <div className="wrap">
                        <h2 id="closing-cta-heading">
                            Bring your favorite{" "}
                            <span className="bookw">moments</span> home
                        </h2>
                        <p className="closing-description">
                            Turn the pages and tell the stories all over again.
                        </p>
                        <div className="start">
                            <LandingImportControls />
                        </div>
                    </div>
                </section>

                <footer className="landing-footer" id="footer">
                    <div className="wrap footer-row">
                        <a
                            className="footer-logo"
                            href="https://ente.com/"
                            aria-label="Ente"
                        >
                            <EnteLogo height={24} />
                        </a>
                        <div
                            className="footer-links"
                            role="navigation"
                            aria-label="Footer"
                        >
                            <a href="https://ente.com/terms/">Terms</a>
                            <a href="https://ente.com/privacy/">Privacy</a>
                        </div>
                    </div>
                </footer>
            </div>
            <div className="sky" aria-hidden="true">
                <canvas className="lvc"></canvas>
            </div>
        </>
    );
}
