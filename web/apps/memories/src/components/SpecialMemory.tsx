import { Button, styled } from "@mui/material";

export const Stage = styled("div")({
    containerType: "size",
    width: "100%",
    height: "100%",
    display: "flex",
    flexDirection: "column",
    alignItems: "center",
    justifyContent: "center",
    cursor: "default",
    color: "white",
    "@media (prefers-reduced-motion: reduce)": {
        "& *": { transition: "none !important", animation: "none !important" },
    },
});

export const Frame = styled("div")({
    position: "relative",
    aspectRatio: "4 / 5",
    borderRadius: 22,
    flexShrink: 0,
    background: "#222",
    touchAction: "none",
    "&:focus-visible": { outline: "2px solid white", outlineOffset: 4 },
});

export function Retry({ onRetry }: { onRetry: () => void }) {
    return (
        <Button variant="outlined" color="inherit" onClick={onRetry}>
            Retry loading photos
        </Button>
    );
}
