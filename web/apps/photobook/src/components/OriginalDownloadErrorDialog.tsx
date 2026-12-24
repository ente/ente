import { useBook, useBookSelector } from "@/context/book";
import { removePhotosFromPages } from "@/lib/bookPageEdits";
import type { Photo } from "@/lib/types";
import { useMediaQuery } from "@mui/material";
import { useState } from "react";
import { MOBILE_QUERY } from "./editorLayout";
import PhotoChoiceDialog from "./PhotoChoiceDialog";

export default function OriginalDownloadErrorDialog({
    open,
    failed,
    onDismiss,
}: {
    open: boolean;
    failed: Photo[];
    onDismiss: () => void;
}) {
    const mobile = useMediaQuery(MOBILE_QUERY, { noSsr: true });
    const { setBook } = useBook("setBook");
    const expiresAt = useBookSelector(
        (state) => state.book.albumAccessExpiresAt,
    );
    const expired = expiresAt !== undefined && expiresAt <= Date.now();
    const [closingFiles, setClosingFiles] = useState<string[]>();
    const fileNames = closingFiles ?? failed.map((photo) => photo.fileName);
    const count = fileNames.length;
    const close = () => {
        setClosingFiles(fileNames);
        onDismiss();
    };
    const remove = () => {
        const ids = new Set(failed.map((photo) => photo.id));
        setBook((book) => ({
            ...book,
            pages: removePhotosFromPages(book.pages, ids),
        }));
        close();
    };
    return (
        <PhotoChoiceDialog
            open={open && !closingFiles}
            icon="warning"
            title={`${count} photo${count === 1 ? "" : "s"} can’t be used`}
            description={
                expired
                    ? `${mobile ? "Remove" : "Remove or replace"} ${count === 1 ? "this photo" : "these photos"} to print.`
                    : `Remove ${count === 1 ? "it" : "them"} to print or contact support.`
            }
            fileNames={fileNames}
            primary={{ label: "Remove from book", onClick: remove }}
            secondary={
                expired
                    ? {
                          label: mobile ? "Close" : "Keep editing",
                          onClick: close,
                      }
                    : {
                          label: "Contact support",
                          href: "mailto:support@ente.com",
                      }
            }
            onClose={close}
            onExited={() => setClosingFiles(undefined)}
        />
    );
}
