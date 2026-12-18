import { Box } from "@mui/material";

interface LoadingSpinnerProps {
    ariaLabel?: string;
    color?: string;
    size?: number;
    trackColor?: string;
}

export function LoadingSpinner({
    ariaLabel = "Loading",
    color = "#08C225",
    size = 26,
    trackColor = "rgba(8, 194, 37, 0.18)",
}: LoadingSpinnerProps) {
    return (
        <Box
            component="span"
            role="status"
            aria-label={ariaLabel}
            sx={{
                animation: "loadingSpinnerSpin 800ms linear infinite",
                border: `2px solid ${trackColor}`,
                borderRadius: "50%",
                borderTopColor: color,
                height: size,
                width: size,
                "@keyframes loadingSpinnerSpin": {
                    to: { transform: "rotate(360deg)" },
                },
            }}
        />
    );
}
