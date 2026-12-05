import { EnteLogo } from "ente-base/components/EnteLogo";
import type { CSSProperties } from "react";
import LandingImportControls from "./LandingImportControls";
import { bookScenes } from "./bookScenes";

export default function LandingContent() {
    return (
        <>
            <nav className="on-green">
                <div className="wrap">
                    <a className="brand" href="#">
                        <img src="/landing/img/ente-branding.svg" alt="ente" />
                        <span>photobook</span>
                    </a>
                </div>
            </nav>

            <div className="opener">
                <div className="glow" aria-hidden="true"></div>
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
                                <span className="w">in</span>
                                <br className="mobile-break" />{" "}
                                <span className="w">a</span>{" "}
                                <span className="w bookw">
                                    photobook
                                    <svg
                                        viewBox="0 0 160 20"
                                        preserveAspectRatio="none"
                                        aria-hidden="true"
                                    >
                                        <path
                                            pathLength="1"
                                            d="M4 14 C 40 6, 96 3, 156 9"
                                        ></path>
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
                        <p className="colophon hcta">
                            <span className="hprice">
                                $99<small>free shipping!</small>
                            </span>
                        </p>
                        <a
                            className="hmore"
                            href="#how"
                            aria-label="Scroll to How it works"
                        >
                            <svg viewBox="0 0 24 24" aria-hidden="true">
                                <path d="M6 9.5l6 6 6-6"></path>
                            </svg>
                        </a>
                    </div>
                </div>
            </div>

            <section className="steps" id="how">
                <div className="wrap">
                    <h2 data-rv="">How it works</h2>
                    <ol
                        className="sgrid"
                        data-rv=""
                        style={{ "--d": ".1s" } as CSSProperties}
                    >
                        <li className="step s1">
                            <div className="vis" aria-hidden="true">
                                <div className="field">
                                    <span className="typed">
                                        https://albums.ente.com/?t=XPA3DE38DR#4VNWGZNbmJP
                                    </span>
                                    <span className="go">Import</span>
                                </div>
                                <div className="tiles">
                                    <span
                                        className="tile"
                                        style={{ "--i": "0" } as CSSProperties}
                                    >
                                        <img
                                            src="/landing/img/how-it-works/5.avif"
                                            alt=""
                                            loading="lazy"
                                        />
                                    </span>
                                    <span
                                        className="tile"
                                        style={{ "--i": "1" } as CSSProperties}
                                    >
                                        <img
                                            src="/landing/img/how-it-works/1.avif"
                                            alt=""
                                            loading="lazy"
                                        />
                                    </span>
                                    <span
                                        className="tile"
                                        style={{ "--i": "2" } as CSSProperties}
                                    >
                                        <img
                                            src="/landing/img/how-it-works/vertical-1.avif"
                                            alt=""
                                            loading="lazy"
                                        />
                                    </span>
                                    <span
                                        className="tile"
                                        style={{ "--i": "3" } as CSSProperties}
                                    >
                                        <img
                                            src="/landing/img/how-it-works/3.avif"
                                            alt=""
                                            loading="lazy"
                                        />
                                    </span>
                                    <span
                                        className="tile"
                                        style={{ "--i": "4" } as CSSProperties}
                                    >
                                        <img
                                            src="/landing/img/how-it-works/6.avif"
                                            alt=""
                                            loading="lazy"
                                        />
                                    </span>
                                    <span
                                        className="tile"
                                        style={{ "--i": "5" } as CSSProperties}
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
                                <strong>Add your photos.</strong> Choose photos
                                from your device or paste an Ente album link.
                            </p>
                        </li>
                        <li className="step s2">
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
                                        <div className="sl r1">
                                            <img
                                                src="/landing/img/how-it-works/2.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                        <div className="sl r2">
                                            <img
                                                src="/landing/img/how-it-works/3.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                        <div className="sl r3">
                                            <img
                                                src="/landing/img/how-it-works/4.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                        <div className="sl r4">
                                            <img
                                                src="/landing/img/how-it-works/5.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                    </div>
                                </div>
                                <div
                                    className="arranged-note"
                                    aria-hidden="true"
                                >
                                    <span>auto arranged</span>
                                    <svg viewBox="0 0 160 80" fill="none">
                                        <path
                                            pathLength="1"
                                            d="M10 5C25 40 85 65 145 64M128 49 145 64 124 74"
                                        />
                                    </svg>
                                </div>
                                <div className="bar">
                                    <i className="ic one">
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="20"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i className="ic two">
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="9.4"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="2"
                                                width="9.4"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i className="ic mix">
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="11"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="14.2"
                                                y="2"
                                                width="7.8"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="14.2"
                                                y="9.6"
                                                width="7.8"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i className="ic grid">
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="2"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="2"
                                                y="9.6"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="9.6"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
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
                                <strong>Make it yours.</strong> We auto arrange
                                your photos into pages. Adjust the layouts and
                                add your own words using our desktop editor.
                            </p>
                        </li>
                        <li className="step s3">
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
                                <strong>Preview and order.</strong> Look through
                                your finished photobook, then place your order
                                for delivery.
                            </p>
                        </li>
                    </ol>

                    <div className="journey" aria-hidden="true">
                        <div className="jstick">
                            <div className="jcopy">
                                <h2 className="jh">
                                    How it{" "}
                                    <span className="youw">
                                        works
                                        <svg
                                            viewBox="0 0 103 11"
                                            preserveAspectRatio="none"
                                            aria-hidden="true"
                                        >
                                            <path d="M0 10.8C38.8 -3.6 84.5 -.5 102.5 2.8"></path>
                                        </svg>
                                    </span>
                                </h2>
                                <ol className="jsteps">
                                    <li className="on">
                                        <b>1</b>
                                        <p>
                                            <strong>Add your photos.</strong>{" "}
                                            Choose photos from your device or
                                            paste an Ente album link.
                                        </p>
                                    </li>
                                    <li>
                                        <b>2</b>
                                        <p>
                                            <strong>Make it yours.</strong> We
                                            auto arrange your photos into pages.
                                            Adjust the layouts and add your own
                                            words using our desktop editor.
                                        </p>
                                    </li>
                                    <li>
                                        <b>3</b>
                                        <p>
                                            <strong>Preview and order.</strong>{" "}
                                            Look through your finished
                                            photobook, then place your order for
                                            delivery.
                                        </p>
                                    </li>
                                </ol>
                                <div className="jbar">
                                    <i></i>
                                </div>
                            </div>
                            <div className="jstage">
                                <div className="jpill">
                                    <span className="jt">
                                        https://albums.ente.com/?t=XPA3DE38DR#4VNWGZNbmJP
                                    </span>
                                    <span className="jgo">Import</span>
                                </div>
                                <div className="jlay">
                                    <i>
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="20"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i>
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="9.4"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="2"
                                                width="9.4"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i>
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="11"
                                                height="14"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="14.2"
                                                y="2"
                                                width="7.8"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="14.2"
                                                y="9.6"
                                                width="7.8"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                    <i>
                                        <svg viewBox="0 0 24 18">
                                            <rect
                                                x="2"
                                                y="2"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="2"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="2"
                                                y="9.6"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                            <rect
                                                x="12.6"
                                                y="9.6"
                                                width="9.4"
                                                height="6.4"
                                                rx="1.2"
                                            ></rect>
                                        </svg>
                                    </i>
                                </div>
                                <div className="jbook">
                                    <div className="jhalf">
                                        <div className="jpage">
                                            <img
                                                className="q7"
                                                src="/landing/img/how-it-works/vertical-1.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                            <img
                                                className="q8"
                                                src="/landing/img/how-it-works/vertical-2.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                    </div>
                                    <div className="jleaf">
                                        <div className="jface f">
                                            <div className="jpage">
                                                <img
                                                    className="q1"
                                                    src="/landing/img/how-it-works/1.avif"
                                                    alt=""
                                                    loading="lazy"
                                                />
                                            </div>
                                        </div>

                                        <div className="jturn">
                                            <div className="tf">
                                                <div className="jpage">
                                                    <img
                                                        className="q6"
                                                        src="/landing/img/how-it-works/6.avif"
                                                        alt=""
                                                        loading="lazy"
                                                    />
                                                </div>
                                            </div>
                                            <div className="tb">
                                                <div className="jpage">
                                                    <img
                                                        className="q2"
                                                        src="/landing/img/how-it-works/2.avif"
                                                        alt=""
                                                        loading="lazy"
                                                    />
                                                    <img
                                                        className="q3"
                                                        src="/landing/img/how-it-works/3.avif"
                                                        alt=""
                                                        loading="lazy"
                                                    />
                                                    <img
                                                        className="q4"
                                                        src="/landing/img/how-it-works/4.avif"
                                                        alt=""
                                                        loading="lazy"
                                                    />
                                                    <img
                                                        className="q5"
                                                        src="/landing/img/how-it-works/5.avif"
                                                        alt=""
                                                        loading="lazy"
                                                    />
                                                </div>
                                            </div>
                                        </div>
                                        <div className="jface b">
                                            <img
                                                className="jcov"
                                                src="/landing/img/how-it-works/cover.avif"
                                                alt=""
                                                loading="lazy"
                                            />
                                        </div>
                                    </div>
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "0" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/1.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "1" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/2.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "2" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/3.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "3" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/4.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "4" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/5.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "5" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/6.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "6" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/vertical-1.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <div
                                    className="jph"
                                    style={{ "--i": "7" } as CSSProperties}
                                >
                                    <img
                                        src="/landing/img/how-it-works/vertical-2.avif"
                                        alt=""
                                        loading="lazy"
                                    />
                                </div>
                                <svg className="jdim" viewBox="0 0 100 75">
                                    <path
                                        pathLength="1"
                                        d="M28.5 69.2H78.2"
                                    ></path>
                                    <path
                                        pathLength="1"
                                        d="M81.4 15.25V66"
                                    ></path>
                                    <path
                                        pathLength="1"
                                        d="M28.5 67.8V70.6M78.2 67.8V70.6M80 15.25H82.8M80 66H82.8"
                                    ></path>
                                    <path
                                        pathLength="1"
                                        d="M17 10C20 13.2 23.2 15 27 15.4"
                                    ></path>
                                    <path
                                        pathLength="1"
                                        d="M25.19 13.83 27 15.4 24.9 16.56"
                                    ></path>
                                </svg>
                                <span className="jlab l1">21 cm</span>
                                <span className="jlab l2">21 cm</span>
                                <span className="jlab l3">lies flat</span>
                                <div
                                    className="arranged-note"
                                    aria-hidden="true"
                                >
                                    <span>auto arranged</span>
                                    <svg viewBox="0 0 160 80" fill="none">
                                        <path
                                            pathLength="1"
                                            d="M10 5C25 40 85 65 145 64M128 49 145 64 124 74"
                                        />
                                    </svg>
                                </div>
                            </div>
                        </div>
                    </div>
                </div>
            </section>

            <section className="pricing" id="pricing">
                <div className="wrap">
                    <h2>
                        <span className="youw">
                            Pricing
                            <svg
                                viewBox="0 0 103 11"
                                preserveAspectRatio="none"
                                aria-hidden="true"
                            >
                                <path
                                    pathLength="1"
                                    d="M0 10.8C38.8 -3.6 84.5 -.5 102.5 2.8"
                                ></path>
                            </svg>
                        </span>
                    </h2>
                    <div className="offer">
                        <div className="vis flipbook">
                            <div
                                className="spread"
                                dangerouslySetInnerHTML={{
                                    __html: bookScenes.spread1,
                                }}
                            />
                        </div>
                        <div className="odet">
                            <h3>Layflat photobook</h3>
                            <p className="price">
                                $99<small>free shipping!</small>
                            </p>
                            <ul>
                                <li>8.3 × 8.3” (210 × 210 mm)</li>
                                <li>Up to 100 pages</li>
                                <li>Matte-laminate hardcover</li>
                                <li>
                                    Gloss-coated E-Photo Lustre paper (190 gsm)
                                </li>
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
                                    <path d="M12 21s-7.5-4.6-9.6-9.2C.9 8.4 2.9 4.5 6.6 4.5c2.1 0 3.6 1.2 5.4 3.1 1.8-1.9 3.3-3.1 5.4-3.1 3.7 0 5.7 3.9 4.2 7.3C19.5 16.4 12 21 12 21z"></path>
                                </svg>
                            </button>
                        </div>
                    </div>
                </div>
            </section>

            <section className="faq" id="faq">
                <div className="wrap">
                    <div className="faq-row">
                        <div className="faq-intro" data-rv="">
                            <h2 className="fh">
                                <span className="youw">
                                    Questions?
                                    <svg
                                        viewBox="0 0 103 11"
                                        preserveAspectRatio="none"
                                        aria-hidden="true"
                                    >
                                        <path
                                            pathLength="1"
                                            d="M0 10.8C38.8 -3.6 84.5 -.5 102.5 2.8"
                                        ></path>
                                    </svg>
                                </span>
                            </h2>
                            <p className="sub">We’ve got you covered.</p>
                        </div>
                        <div
                            className="faq-answers"
                            data-rv=""
                            style={{ "--d": ".12s" } as CSSProperties}
                        >
                            <div className="list">
                                <details name="faq" open>
                                    <summary>
                                        How much does a photobook cost?
                                    </summary>
                                    <p>
                                        $99 USD, with free standard shipping.
                                        Customs duties and import taxes, if any,
                                        aren’t included.
                                    </p>
                                </details>
                                <details name="faq">
                                    <summary>
                                        Can I customize my photobook?
                                    </summary>
                                    <p>
                                        Yes! Rearrange photos, change layouts
                                        and edit text on desktop. Your draft is
                                        saved in the same browser on the same
                                        device, so you can finish it later.
                                    </p>
                                </details>
                                <details name="faq">
                                    <summary>
                                        When will my photobook arrive?
                                    </summary>
                                    <p>
                                        Printing usually takes 4–6 days, plus
                                        shipping time, which varies by
                                        destination. We’ll email you when your
                                        book ships.
                                    </p>
                                </details>
                                <details name="faq">
                                    <summary>
                                        How long do you keep my photobook files?
                                    </summary>
                                    <p>
                                        We delete your book’s PDF after
                                        dispatch, or after seven days if you
                                        don’t complete payment. Our printing
                                        partner deletes its copy 45 days after
                                        dispatch.
                                    </p>
                                </details>
                                <details name="faq">
                                    <summary>I still have questions</summary>
                                    <p>
                                        Email us at{" "}
                                        <a href="mailto:support@ente.com">
                                            support@ente.com
                                        </a>
                                        . We’re happy to help!
                                    </p>
                                </details>
                            </div>
                        </div>
                    </div>
                </div>
            </section>

            <div className="closing">
                <section
                    className="closing-cta"
                    aria-labelledby="closing-cta-heading"
                >
                    <div className="wrap">
                        <h2 id="closing-cta-heading">
                            Make a book of your favorite{" "}
                            <span className="bookw">
                                moments
                                <svg
                                    viewBox="0 0 160 20"
                                    preserveAspectRatio="none"
                                    aria-hidden="true"
                                >
                                    <path d="M4 14 C 40 6, 96 3, 156 9"></path>
                                </svg>
                            </span>
                        </h2>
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
                            <a href="https://ente.com/contact/">Contact</a>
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
