import { useBook } from "@/context/book";
import { uiColors } from "@/theme/colors";
import { Box, CircularProgress, Fade, useMediaQuery } from "@mui/material";
import { useEffect, useRef, useState } from "react";
import { MOBILE_QUERY } from "./editorLayout";
import { CheckIcon } from "./icons";

const MIN_SAVING_DURATION_MS = 1000;

export default function BookSaveStatus() {
    const { saveStatus } = useBook("saveStatus");
    const reducedMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
    const [displayedStatus, setDisplayedStatus] = useState(saveStatus);
    const savingStartedAt = useRef<number | null>(null);

    useEffect(() => {
        if (saveStatus !== "saved") {
            savingStartedAt.current =
                saveStatus === "saving" ? performance.now() : null;
            setDisplayedStatus(saveStatus);
            return;
        }

        const remaining =
            savingStartedAt.current === null
                ? 0
                : Math.max(
                      0,
                      MIN_SAVING_DURATION_MS -
                          (performance.now() - savingStartedAt.current),
                  );
        const timeout = window.setTimeout(
            () => setDisplayedStatus("saved"),
            remaining,
        );
        return () => window.clearTimeout(timeout);
    }, [saveStatus]);

    const visibleStatus = saveStatus === "saved" ? displayedStatus : saveStatus;

    return (
        <Box
            component="span"
            role="status"
            aria-atomic="true"
            sx={{
                display: "inline-grid",
                [`@media ${MOBILE_QUERY}`]: { display: "none" },
                flexShrink: 0,
                ml: 1.5,
                color: uiColors.muted,
                fontSize: 12,
                lineHeight: "18px",
                whiteSpace: "nowrap",
                visibility: saveStatus === null ? "hidden" : "visible",
            }}
        >
            {(["saved", "saving"] as const).map((state) => (
                <Fade
                    key={state}
                    in={visibleStatus === state}
                    timeout={reducedMotion ? 0 : 300}
                    appear={false}
                    mountOnEnter={state === "saving"}
                    unmountOnExit={state === "saving"}
                >
                    <Box
                        component="span"
                        aria-hidden={visibleStatus !== state}
                        sx={{
                            gridArea: "1 / 1",
                            display: "inline-grid",
                            gridTemplateColumns: "14px auto",
                            alignItems: "center",
                            columnGap: "6px",
                        }}
                    >
                        {state === "saved" ? (
                            <CheckIcon aria-hidden sx={{ fontSize: 14 }} />
                        ) : (
                            <CircularProgress
                                aria-hidden
                                size={12}
                                thickness={4}
                                color="inherit"
                                disableShrink
                                sx={{
                                    justifySelf: "center",
                                    "@media (prefers-reduced-motion: reduce)": {
                                        animation: "none",
                                    },
                                }}
                            />
                        )}
                        <Box component="span">
                            {state === "saving"
                                ? "Saving…"
                                : "Saved in this browser"}
                        </Box>
                    </Box>
                </Fade>
            ))}
        </Box>
    );
}
