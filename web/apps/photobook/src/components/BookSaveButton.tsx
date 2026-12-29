import { useBook } from "@/context/book";
import { editorToolbarButtonSx } from "@/theme/buttons";
import { uiColors } from "@/theme/colors";
import { Button, CircularProgress } from "@mui/material";
import { visuallyHidden } from "@mui/utils";
import { useEffect, useId, useState } from "react";
import { CheckIcon, SaveIcon } from "./icons";

const SPINNER_SETTLE_MS = 650;
const CONFIRMATION_MS = 1000;

type Feedback = "idle" | "spinner" | "check";

export default function BookSaveButton() {
    const { saveStatus, saveNow, processingPhotos } = useBook(
        "saveStatus",
        "saveNow",
        "processingPhotos",
    );
    const [feedback, setFeedback] = useState<Feedback>("idle");
    const statusID = useId();

    useEffect(() => {
        if (saveStatus === "saving") setFeedback("spinner");
        else if (saveStatus === "failed") setFeedback("idle");
    }, [saveStatus]);

    useEffect(() => {
        if (saveStatus !== "saved" || feedback === "idle") return;
        const finishing = feedback === "spinner";
        const timer = window.setTimeout(
            () => setFeedback(finishing ? "check" : "idle"),
            finishing ? SPINNER_SETTLE_MS : CONFIRMATION_MS,
        );
        return () => window.clearTimeout(timer);
    }, [saveStatus, feedback]);

    const handleSave = () => {
        setFeedback("spinner");
        saveNow();
    };
    const saving = saveStatus === "saving" || feedback === "spinner";
    const caption =
        saveStatus === "failed" ? "Retry save" : saving ? "Saving…" : "Saved";

    return (
        <>
            <Button
                aria-label={saveStatus === "failed" ? "Retry save" : "Save"}
                aria-describedby={statusID}
                onClick={handleSave}
                disabled={processingPhotos}
                sx={{
                    ...editorToolbarButtonSx,
                    ...(saveStatus === "failed"
                        ? { color: uiColors.danger }
                        : {
                              color: uiColors.paper,
                              minWidth: 40,
                              width: 40,
                              "&&": { px: 0 },
                          }),
                    "& > [aria-hidden]": { pointerEvents: "none" },
                }}
            >
                {saveStatus === "failed" ? (
                    "Retry save"
                ) : saving ? (
                    <CircularProgress
                        aria-hidden
                        size={18}
                        thickness={4}
                        color="inherit"
                        disableShrink
                        sx={{
                            animationDuration: "2s",
                            "@media (prefers-reduced-motion: reduce)": {
                                animation: "none",
                            },
                        }}
                    />
                ) : feedback === "check" ? (
                    <CheckIcon
                        aria-hidden
                        data-testid="save-confirmation"
                        strokeWidth={2.5}
                        sx={{ fontSize: 20 }}
                    />
                ) : (
                    <SaveIcon aria-hidden sx={{ fontSize: 20 }} />
                )}
            </Button>
            <span id={statusID} role="status" style={visuallyHidden}>
                {caption}
            </span>
        </>
    );
}
