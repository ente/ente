import { usePhotoImport } from "@/hooks/usePhotoImport";
import { imageFileAccept } from "@/lib/imageFormats";
import { TextField } from "@mui/material";
import { useState } from "react";
import EntePasswordDialog from "./EntePasswordDialog";
import PhotoChoiceDialog from "./PhotoChoiceDialog";

export default function PhotoImportControls() {
    const {
        fileInputRef,
        handleFiles,
        enteStage,
        enteUrl,
        setEnteUrl,
        handleImportEnte,
        closeEnteDialog,
        entePassword,
        entePasswordError,
        verifyingPassword,
        setEntePassword,
        handleSubmitPassword,
        handleCancelPassword,
        handleReplaceBook,
        skippedPhotoCount,
        skippedPhotoNames,
        hasFailedImports,
        clearSkippedPhotos,
        importActive,
        fromFiles,
        processingPhotos,
    } = usePhotoImport();
    const [skippedPhotosClosing, setSkippedPhotosClosing] = useState(false);
    const closeSkippedPhotos = () => setSkippedPhotosClosing(true);
    return (
        <>
            <input
                ref={fileInputRef}
                type="file"
                accept={imageFileAccept}
                multiple
                hidden
                onChange={(event) => {
                    if (event.currentTarget.files)
                        void handleFiles(event.currentTarget.files);
                    event.currentTarget.value = "";
                }}
            />
            <PhotoChoiceDialog
                open={
                    skippedPhotoCount > 0 &&
                    !importActive &&
                    !processingPhotos &&
                    !skippedPhotosClosing
                }
                icon="warning"
                title={`${skippedPhotoCount} photo${skippedPhotoCount === 1 ? "" : "s"} skipped`}
                description={
                    hasFailedImports
                        ? "We couldn't load these photos. Check that they open on your device and use a supported format."
                        : "Photos in unsupported formats were skipped and weren't added to your book."
                }
                fileNames={skippedPhotoNames}
                primary={{ label: "Got it", onClick: closeSkippedPhotos }}
                onClose={closeSkippedPhotos}
                onExited={() => {
                    clearSkippedPhotos();
                    setSkippedPhotosClosing(false);
                }}
            />
            <PhotoChoiceDialog
                open={enteStage === "url"}
                title="Import another album"
                description="Paste an Ente album link to import its photos."
                primary={{
                    label: "Import",
                    onClick: () => {
                        void handleImportEnte();
                    },
                    disabled: !enteUrl.trim(),
                }}
                onClose={closeEnteDialog}
            >
                <TextField
                    autoFocus
                    fullWidth
                    label="Ente album link"
                    value={enteUrl}
                    autoComplete="off"
                    slotProps={{
                        htmlInput: { inputMode: "url", spellCheck: false },
                    }}
                    onChange={(event) => setEnteUrl(event.target.value)}
                    onKeyDown={(event) => {
                        if (event.key === "Enter" && enteUrl.trim()) {
                            event.preventDefault();
                            void handleImportEnte();
                        }
                    }}
                />
            </PhotoChoiceDialog>
            <EntePasswordDialog
                open={enteStage === "password"}
                password={entePassword}
                error={entePasswordError}
                submitting={verifyingPassword}
                onPasswordChange={setEntePassword}
                onSubmit={handleSubmitPassword}
                onCancel={handleCancelPassword}
            />
            <PhotoChoiceDialog
                open={enteStage === "replace"}
                icon="book"
                title="Start a new book?"
                description={
                    fromFiles
                        ? "Importing these photos will replace the photobook saved in this browser."
                        : "Importing this album will replace the photobook saved in this browser."
                }
                primary={{
                    label: "Replace book",
                    onClick: () => handleReplaceBook(true),
                }}
                secondary={{
                    label: "Continue existing photobook",
                    onClick: () => handleReplaceBook(false),
                }}
                onClose={() => handleReplaceBook(false)}
            />
        </>
    );
}
