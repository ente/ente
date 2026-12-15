import { keyframes, styled } from "@mui/material";
import type { PropsWithChildren } from "react";
import { Trans } from "react-i18next";

const appear = keyframes({
    from: { opacity: 0, transform: "translateY(0.45em) rotate(3deg)" },
    to: { opacity: 1, transform: "none" },
});

const draw = keyframes({
    from: { strokeDashoffset: 1, visibility: "hidden" },
    to: { strokeDashoffset: 0, visibility: "visible" },
});

const fadeOut = keyframes({ to: { opacity: 0, visibility: "hidden" } });

export const PhotobookCaption = ({ onDismiss }: { onDismiss: () => void }) => (
    <Caption
        onAnimationEnd={(event) => {
            if (event.target === event.currentTarget) onDismiss();
        }}
    >
        <Trans
            i18nKey="photobook_tagline"
            components={{ line: <span />, book: <BookWord /> }}
        />
    </Caption>
);

const BookWord = ({ children }: PropsWithChildren) => (
    <em>
        {children}
        <svg viewBox="0 0 160 20" strokeWidth="6.5" aria-hidden="true">
            <path pathLength="1" d="M4 14 C40 6 96 3 156 9" />
            <g>
                <path
                    pathLength="1"
                    d="M156 9 C204 14 221 68 249 48 C275 29 268 -9 246 4 C214 23 258 78 337 5"
                />
                <path pathLength="1" d="M337 5 Q321 9 306 7" />
                <path pathLength="1" d="M337 5 Q335 20 328 34" />
            </g>
        </svg>
    </em>
);

const Caption = styled("div")(({ theme }) => ({
    position: "absolute",
    right: "2em",
    top: "-1.1em",
    width: "max-content",
    maxWidth: "28vw",
    transformOrigin: "right top",
    rotate: "-10deg",
    animation: `${fadeOut} 320ms ease-in-out 3.1s forwards`,
    pointerEvents: "none",
    userSelect: "none",
    color: "white",
    font: '700 clamp(15px, min(2.35vw, 4.1vh), 40px)/1.06 "Outfit Variable", sans-serif',
    letterSpacing: "-0.025em",
    wordSpacing: "0.06em",
    "& > span": { display: "block" },
    "& em": {
        position: "relative",
        display: "inline-block",
        font: '400 1.16em/1 "Gochi Hand", cursive',
        letterSpacing: 0,
        paddingRight: "0.1em",
        marginRight: "-0.1em",
        background: "var(--photobook-green)",
        backgroundClip: "text",
        color: "transparent",
    },
    "& svg": {
        position: "absolute",
        left: "-2%",
        bottom: "-0.06em",
        width: "104%",
        fill: "none",
        stroke: "#f2c14e",
        strokeLinecap: "round",
        overflow: "visible",
    },
    "@media (max-height: 480px)": { top: "-1.9em" },
    [theme.breakpoints.down("sm")]: {
        top: "auto",
        bottom: "calc(100% + 16px)",
        right: "50%",
        translate: "50% 0",
        transformOrigin: "center",
        rotate: "-3deg",
        fontSize: "min(5vw, 21px)",
        maxWidth: "calc(100vw - 64px)",
        "& svg g": { display: "none" },
    },
    "@media (prefers-reduced-motion: reduce)": { animationDuration: "0s" },
    "@media (prefers-reduced-motion: no-preference)": {
        "& > span": {
            animation: `${appear} 520ms cubic-bezier(.2,.85,.25,1) both`,
            "&:nth-of-type(2)": { animationDelay: "110ms" },
            "&:nth-of-type(3)": { animationDelay: "220ms" },
        },
        "& path": {
            strokeDasharray: 1,
            animation: `${draw} 270ms cubic-bezier(.35,0,.65,.55) 490ms both`,
        },
        "& g path": {
            animation: `${draw} 120ms ease-out 1270ms both`,
            "&:first-child": {
                animation: `${draw} 510ms cubic-bezier(.3,.38,.72,.6) 760ms both`,
            },
            "&:last-child": { animationDelay: "1310ms" },
        },
    },
}));
