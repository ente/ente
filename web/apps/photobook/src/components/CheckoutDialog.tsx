import type {
    CheckedDeliveryDestination,
    DeliveryDestination,
} from "@/lib/checkout";
import type { PrintBinding } from "@/lib/printProducts";
import { dialogPaperSx } from "@/theme/dialogs";
import { Box, Collapse, Dialog, useMediaQuery } from "@mui/material";
import { useId } from "react";
import CheckoutProgressContent, {
    type CheckoutProgress,
} from "./CheckoutProgressContent";
import DeliveryForm from "./DeliveryForm";

export default function CheckoutDialog({
    cover,
    pages,
    progress,
    onClose,
    onDestinationChange,
    onContinue,
}: {
    cover: PrintBinding;
    pages: number;
    progress?: CheckoutProgress;
    onClose: () => void;
    onDestinationChange: (
        destination: CheckedDeliveryDestination | null,
    ) => void;
    onContinue: (destination: DeliveryDestination) => void;
}) {
    const id = useId();
    const reducedMotion = useMediaQuery("(prefers-reduced-motion: reduce)");
    return (
        <Dialog
            open
            onClose={progress ? undefined : onClose}
            maxWidth={false}
            aria-labelledby={
                progress ? "checkout-progress-title" : id + "-title"
            }
            aria-describedby={
                progress ? "checkout-progress-description" : id + "-description"
            }
            slotProps={{
                paper: { sx: dialogPaperSx },
                backdrop: { sx: { bgcolor: "rgba(0,0,0,0.5)" } },
            }}
        >
            <Box sx={{ display: "grid" }}>
                <Collapse
                    in={!progress}
                    collapsedSize={300}
                    timeout={reducedMotion ? 0 : 220}
                    unmountOnExit
                    inert={!!progress}
                    sx={{
                        gridArea: "1 / 1",
                        opacity: progress ? 0 : 1,
                        transitionProperty: "height, opacity",
                    }}
                >
                    <DeliveryForm
                        id={id}
                        cover={cover}
                        pages={pages}
                        title="Choose a destination"
                        description="Choose your shipping country or region. You’ll enter your full address at checkout."
                        onClose={progress ? undefined : onClose}
                        onDestinationChange={onDestinationChange}
                        onContinue={onContinue}
                    />
                </Collapse>
                {progress && <CheckoutProgressContent progress={progress} />}
            </Box>
        </Dialog>
    );
}
