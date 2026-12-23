import { keyframes, styled } from "@mui/material";

const twinkle = keyframes({
    "0%, 65%, 100%": { opacity: 0.35 },
    "30%": { opacity: 1, filter: "drop-shadow(0 0 2px currentColor)" },
});

const Star = styled("svg")({
    position: "absolute",
    translate: "-50% -50%",
    fill: "currentColor",
    "@media (prefers-reduced-motion: no-preference)": {
        animation: `${twinkle} 3s ease-in-out infinite`,
    },
});

const stars = [
    {
        left: "89%",
        top: "-37px",
        width: 19,
        color: "#f4c779",
        rotate: "8deg",
        animationDelay: "0s",
    },
    {
        left: "76%",
        top: "-27px",
        width: 10,
        color: "#ade4c0",
        rotate: "-9deg",
        animationDelay: "-2s",
    },
    {
        left: "calc(100% + 28px)",
        top: "23%",
        width: 10,
        color: "#f6ebd5",
        rotate: "5deg",
        animationDelay: "-0.5s",
    },
    {
        left: "-27px",
        top: "89%",
        width: 11,
        color: "#f4c779",
        rotate: "-8deg",
        animationDelay: "-2.5s",
    },
    {
        left: "9%",
        top: "calc(100% + 31px)",
        width: 14,
        color: "#f6ebd5",
        rotate: "-6deg",
        animationDelay: "-1s",
    },
];

export const PhotobookCoverStars = () =>
    stars.map((star) => (
        <Star key={star.left} style={star} viewBox="0 0 20 26">
            <path d="M10 0Q11.6 11 20 13Q11.6 15 10 26Q8.4 15 0 13Q8.4 11 10 0Z" />
        </Star>
    ));
