import { useBook } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import { useState } from "react";
import PhotoChoiceDialog from "./PhotoChoiceDialog";

export default function OriginalDownloadErrorDialog() {
    const { photos, waitForEnteOriginals } = useBook(
        "photos",
        "waitForEnteOriginals",
    );
    const { importActive, skippedPhotoCount } = usePhotoImport();
    const [dismissed, setDismissed] = useState<Set<string>>(() => new Set());
    const failed = photos.filter(
        (photo) =>
            photo.originalStatus === "failed" && !dismissed.has(photo.id),
    );
    const ids = failed.map((photo) => photo.id);
    const close = () =>
        setDismissed(
            (previous) =>
                new Set([...previous, ...photos.map((photo) => photo.id)]),
        );
    const retry = async () => {
        close();
        if (!(await waitForEnteOriginals(ids))) {
            setDismissed(
                (previous) =>
                    new Set([...previous].filter((id) => !ids.includes(id))),
            );
        }
    };
    return (
        <PhotoChoiceDialog
            open={!importActive && skippedPhotoCount === 0 && failed.length > 0}
            icon="warning"
            title="Some photos couldn't be loaded"
            description="You can keep editing with previews. Photos used in your book must load at full resolution before you can download or print it."
            primary={{
                label: "Try again",
                onClick: () => {
                    void retry();
                },
            }}
            secondary={{ label: "Keep editing", onClick: close }}
            onClose={close}
        />
    );
}
