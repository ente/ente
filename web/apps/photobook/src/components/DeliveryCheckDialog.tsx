import type { CheckedDeliveryDestination } from "@/lib/checkout";
import {
    getBindingPrintSelection,
    getPrintPageCountError,
    getPrintProduct,
    type PrintBinding,
} from "@/lib/printProducts";
import { dialogPaperSx } from "@/theme/dialogs";
import { Dialog } from "@mui/material";
import { useId } from "react";
import DeliveryForm from "./DeliveryForm";
import PrintValidationDialog from "./PrintValidationDialog";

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
    const selection = getBindingPrintSelection(cover);
    const error = getPrintPageCountError(
        getPrintProduct(selection.productId)!,
        pages,
    );
    if (error)
        return (
            <PrintValidationDialog
                validation={{ selection, pageCount: pages, error }}
                onClose={onClose}
                actionLabel="Back to editing"
            />
        );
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
                description="Before you make it yours, check that we can deliver your photobook to you."
                onClose={onClose}
                onDestinationChange={onDestinationChange}
            />
        </Dialog>
    );
}
