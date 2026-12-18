import { Box, keyframes } from "@mui/material";
import type { ReactNode } from "react";
import { LARGE_DESKTOP_QUERY } from "./viewerStyles";

const turnStart = (turn: number) => turn * (230 + 45 * turn);
const closeDuration = 2000;

const closeBook = keyframes({
    from: { transform: "translateX(50%) scale(var(--open-scale))" },
    to: { transform: "translateX(0) scale(1)" },
});

const closeSpread = keyframes({
    from: {
        width: "calc(200% * var(--open-scale))",
        height: "calc(100% * var(--open-scale))",
        transform: "scale(calc(1 / var(--open-scale)))",
    },
    to: { width: "100%", height: "100%", transform: "scale(1)" },
});
const fadeIn = keyframes({ from: { opacity: 0.35 }, to: { opacity: 1 } });
const fadeOut = keyframes({ from: { opacity: 1 }, to: { opacity: 0 } });

const turnLeft = keyframes({
    from: { transform: "rotateY(0deg)" },
    to: { transform: "rotateY(180deg)" },
});

const turnRight = keyframes({
    from: { transform: "rotateY(-180deg)" },
    to: { transform: "rotateY(0deg)" },
});

const shade = keyframes({
    "0%, 100%": { opacity: 0 },
    "50%": { opacity: 0.22 },
});

interface BookIntroProps {
    onEnd: () => void;
    decoration?: ReactNode;
    pageSize: number;
    overhang: number;
    singlePage: boolean;
    sheets: ReactNode[];
    children: ReactNode;
}

export function BookIntro({
    onEnd,
    decoration,
    pageSize,
    overhang,
    singlePage,
    sheets,
    children,
}: BookIntroProps) {
    const active = sheets.length > 0;
    const coverTurn = sheets.length / 2 - 1;
    const coverDelay = turnStart(coverTurn);
    const closing = `${closeDuration}ms var(--close-easing) ${coverDelay}ms both`;

    const top = singlePage ? overhang : 0;
    const coverHeight = pageSize + overhang * 2;
    const stage = {
        position: "relative",
        width: pageSize + overhang,
        height: singlePage ? coverHeight : pageSize,
        perspective: pageSize * 6,
        perspectiveOrigin: "left center",
        transformOrigin: "left center",
        "--open-scale": singlePage ? 0.46 : 0.88,
        "--close-easing": "cubic-bezier(.39,0,.25,1)",
        animation: `${closeBook} ${closing}`,
        [`@media ${LARGE_DESKTOP_QUERY} and (max-height: 1200px)`]: {
            "--open-scale": 0.8,
            perspective: pageSize * 9,
            "--close-easing": "cubic-bezier(.5,0,.4,1)",
        },
    };

    const faceStyle = (index: number) => {
        const left = index % 2 === 1;
        const turn = coverTurn - Math.floor(index / 2);
        const timing =
            turn === coverTurn
                ? `1900ms cubic-bezier(.34,.08,.38,1) ${coverDelay}ms both`
                : `${1050 + turn * 140}ms cubic-bezier(.3,.16,.44,.98) ${turnStart(turn) - 150}ms both`;
        return {
            position: "absolute",
            top: index === 0 ? 0 : top,
            ...(left ? { right: "100%" } : { left: 0 }),
            width: pageSize,
            height: index === 0 ? stage.height : pageSize,
            zIndex: left ? index : sheets.length - index + 1,
            transformOrigin: left ? "right center" : "left center",
            backfaceVisibility: "hidden",
            ...(index < sheets.length && {
                animation: `${left ? turnLeft : turnRight} ${timing}`,
                "&::before": {
                    content: '""',
                    position: "absolute",
                    inset: 0,
                    zIndex: 3,
                    background: `linear-gradient(to ${left ? "left" : "right"}, #221805, #22180544)`,
                    animation: `${shade} ${timing}`,
                    pointerEvents: "none",
                },
            }),
        };
    };

    return (
        <Box
            onAnimationEnd={(event) => {
                if (event.target === event.currentTarget) onEnd();
            }}
            sx={active ? stage : { display: "contents" }}
        >
            {active && decoration && (
                <Box
                    aria-hidden
                    sx={{
                        position: "absolute",
                        top: "50%",
                        right: 0,
                        translate: "0 -50%",
                        transformOrigin: "right center",
                        pointerEvents: "none",
                        animation: [
                            `${closeSpread} ${closing}`,
                            `${fadeIn} ${Math.min(180, coverDelay)}ms ease-out`,
                            `${fadeOut} 900ms ease-in-out ${coverDelay}ms forwards`,
                        ].join(", "),
                    }}
                >
                    {decoration}
                </Box>
            )}
            {active && (
                <Box
                    data-preview-board="right"
                    sx={{
                        position: "absolute",
                        top: top - overhang,
                        width: stage.width,
                        height: coverHeight,
                    }}
                />
            )}
            <Box sx={active ? faceStyle(0) : { display: "contents" }}>
                {children}
            </Box>
            {sheets.map((sheet, i) => (
                <Box
                    key={i}
                    aria-hidden
                    data-spine-edge={i % 2 === 0 ? "right" : "left"}
                    sx={faceStyle(i + 1)}
                >
                    {sheet}
                </Box>
            ))}
        </Box>
    );
}
