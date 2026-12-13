import { useBook } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import { removePhotosFromPages } from "@/lib/bookPageEdits";
import type { Photo } from "@/lib/types";
import { useState } from "react";
import PhotoChoiceDialog from "./PhotoChoiceDialog";

export default function OriginalDownloadErrorDialog() {
    const { blockedEntePhotos, setBook } = useBook(
        "blockedEntePhotos",
        "setBook",
    );
    const { importActive, skippedPhotoCount } = usePhotoImport();
    const [dismissedFailures, setDismissedFailures] =
        useState<WeakSet<Photo>>();
    const [closingFiles, setClosingFiles] = useState<string[]>();
    const failed = blockedEntePhotos.filter(
        (photo) =>
            photo.originalStatus === "failed" && !dismissedFailures?.has(photo),
    );
    const fileNames = closingFiles ?? failed.map((photo) => photo.fileName);
    const count = fileNames.length;
    const close = () => {
        setClosingFiles(fileNames);
        setDismissedFailures(new WeakSet(blockedEntePhotos));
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
            open={
                !importActive &&
                skippedPhotoCount === 0 &&
                !closingFiles &&
                count > 0 &&
                !blockedEntePhotos.some(
                    (photo) => photo.originalStatus === "pending",
                )
            }
            icon="warning"
            title={`${count} photo${count === 1 ? "" : "s"} can’t be used`}
            description={`Remove ${count === 1 ? "it" : "them"} to print or contact support.`}
            fileNames={fileNames}
            primary={{ label: "Remove from book", onClick: remove }}
            secondary={{
                label: "Contact support",
                href: "mailto:support@ente.com",
            }}
            onClose={close}
            onExited={() => setClosingFiles(undefined)}
        />
    );
}
