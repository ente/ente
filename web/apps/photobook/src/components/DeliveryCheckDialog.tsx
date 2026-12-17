import type { CheckedDeliveryDestination } from "@/lib/checkout";
import type { PrintBinding } from "@/lib/printProducts";
import { dialogPaperSx } from "@/theme/dialogs";
import { Dialog } from "@mui/material";
import { useId } from "react";
import DeliveryForm from "./DeliveryForm";

export default function DeliveryCheckDialog({
    cover,
    pages,
    onClose,
    onDestinationChange,
}: {
    cover: PrintBinding;
    pages: number;
    onClose: () => void;
    onDestinationChange: (
        destination: CheckedDeliveryDestination | null,
    ) => void;
}) {
    const id = useId();
    return (
        <Dialog
            open
            onClose={onClose}
            maxWidth={false}
            aria-labelledby={id + "-title"}
            aria-describedby={id + "-description"}
            slotProps={{
                paper: { sx: dialogPaperSx },
                backdrop: { sx: { bgcolor: "rgba(0,0,0,0.5)" } },
            }}
        >
            <DeliveryForm
                id={id}
                cover={cover}
                pages={pages}
                title="Check delivery"
                description="Choose your country or region to check whether we can ship this book there."
                onClose={onClose}
                onDestinationChange={onDestinationChange}
            />
        </Dialog>
    );
}
