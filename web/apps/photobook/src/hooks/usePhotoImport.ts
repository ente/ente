import { useBook, useBookSelector } from "@/context/book";
import {
    albumImportIssue,
    type AlbumImportIssue,
} from "@/lib/ente/import-error";
import { splitImageFiles } from "@/lib/imageFormats";
import { useRouter } from "next/router";
import {
    createContext,
    createElement,
    useCallback,
    useContext,
    useEffect,
    useRef,
    useState,
    type ReactNode,
} from "react";

type EnteDialogStage = "closed" | "url" | "password" | "replace";

interface AlbumImportOptions {
    linkDeviceToken?: string;
    confirmReplacement?: boolean;
}

function usePhotoImportSession() {
    const router = useRouter();
    const hasBook = useBookSelector((state) => state.book.pages.length > 0);
    const {
        addPhotos,
        addEntePhotos,
        processingPhotos,
        processingProgress,
        skippedOnRestore,
        clearSkippedOnRestore,
        setAppView,
        setDeliveryDestination,
        loading,
    } = useBook(
        "addPhotos",
        "addEntePhotos",
        "processingPhotos",
        "processingProgress",
        "skippedOnRestore",
        "clearSkippedOnRestore",
        "setAppView",
        "setDeliveryDestination",
        "loading",
    );
    const fileInputRef = useRef<HTMLInputElement>(null);
    const [dragOver, setDragOver] = useState(false);
    const [importError, setImportError] = useState<string | null>(null);
    const [skipped, setSkippedPhotos] = useState<{
        unsupported: string[];
        failed?: string[];
    }>();
    const clearSkippedPhotos = useCallback(() => {
        setSkippedPhotos(undefined);
        if (router.pathname === "/app") clearSkippedOnRestore();
    }, [router.pathname, clearSkippedOnRestore]);
    const [importActive, setImportActive] = useState(false);
    const [importCompleted, setImportCompleted] = useState(false);
    const [deliveryCheckPending, setDeliveryCheckPending] = useState(false);
    const dismissDeliveryCheck = useCallback(
        () => setDeliveryCheckPending(false),
        [],
    );
    useEffect(() => {
        if (importCompleted && hasBook && router.pathname === "/app")
            setImportActive(false);
    }, [importCompleted, hasBook, router.pathname]);
    const clearImportCompleted = useCallback(
        () => setImportCompleted(false),
        [],
    );
    const [importing, setImporting] = useState(false);
    const importingRef = useRef(false);
    const retryFilesRef = useRef<File[]>([]);

    const [enteStage, setEnteStage] = useState<EnteDialogStage>("closed");
    const [enteUrl, setEnteUrl] = useState("");
    const [entePassword, setEntePassword] = useState("");
    const [enteError, setEnteError] = useState<AlbumImportIssue | null>(null);
    const [entePasswordError, setEntePasswordError] = useState<string>();
    const [verifyingPassword, setVerifyingPassword] = useState(false);
    const passwordResolverRef = useRef<((pw: string | null) => void) | null>(
        null,
    );
    const replacementResolverRef = useRef<((replace: boolean) => void) | null>(
        null,
    );
    const handoffRef = useRef<{
        url: string;
        options: AlbumImportOptions;
    } | null>(null);

    const beginImport = useCallback(() => {
        if (loading || importingRef.current) return false;
        importingRef.current = true;
        setImportActive(true);
        setImportCompleted(false);
        setDeliveryCheckPending(false);
        setImporting(true);
        setImportError(null);
        setSkippedPhotos(undefined);
        setEnteError(null);
        setEnteStage("closed");
        setAppView("edit");
        void router.push("/app");
        return true;
    }, [loading, router, setAppView]);

    const dismissImport = useCallback(() => {
        if (importingRef.current) return;
        setSkippedPhotos(undefined);
        setImportActive(false);
        setImportError(null);
        setEnteError(null);
        retryFilesRef.current = [];
        handoffRef.current = null;
    }, []);

    const chooseAnotherAlbum = useCallback(() => {
        setEnteUrl("");
        setEnteStage("url");
    }, []);

    const closeEnteDialog = useCallback(() => {
        setEnteUrl(handoffRef.current?.url ?? "");
        setEnteStage("closed");
    }, []);

    const requestPassword = useCallback(
        (error?: string): Promise<string | null> => {
            return new Promise((resolve) => {
                passwordResolverRef.current = resolve;
                if (!error) setEntePassword("");
                setEntePasswordError(error);
                setVerifyingPassword(false);
                setEnteError(null);
                setEnteStage("password");
            });
        },
        [],
    );

    const importEnteAlbum = useCallback(
        async (albumUrl: string, options: AlbumImportOptions = {}) => {
            const url = albumUrl.trim();
            if (!url) {
                setEnteError({
                    message: "Paste the album link first.",
                    canRetry: false,
                });
                return;
            }
            if (!beginImport()) return;
            setEnteUrl(url);
            handoffRef.current = { url, options };
            retryFilesRef.current = [];

            try {
                const { prepareEnteAlbum } = await import("@/lib/ente/import");
                const { credentials, files, skippedPhotos } =
                    await prepareEnteAlbum(
                        url,
                        requestPassword,
                        options.linkDeviceToken,
                    );
                setEnteStage("closed");
                setVerifyingPassword(false);
                if (!files.length && skippedPhotos.length > 0) {
                    setSkippedPhotos({ unsupported: skippedPhotos });
                    setImportActive(false);
                    handoffRef.current = null;
                    return;
                }
                if (!files.length)
                    throw new Error(
                        "This album has no photos we can import. Add photos to the album, then try again.",
                    );
                if (hasBook && options.confirmReplacement) {
                    const replace = await new Promise<boolean>((resolve) => {
                        replacementResolverRef.current = resolve;
                        setEnteStage("replace");
                    });
                    if (!replace) {
                        setImportActive(false);
                        handoffRef.current = null;
                        return;
                    }
                }
                const failed = await addEntePhotos(credentials, files);
                setSkippedPhotos({ unsupported: skippedPhotos, failed });
                if (failed.length === files.length)
                    throw new Error(
                        "We couldn't prepare any photos from this album.",
                    );
                handoffRef.current = null;
                setEnteUrl("");
                setDeliveryDestination(null);
                setDeliveryCheckPending(true);
                setImportCompleted(true);
            } catch (e) {
                const cancelled =
                    (e as { cancelled?: boolean } | null)?.cancelled === true;
                if (cancelled) {
                    setImportActive(false);
                    return;
                }
                setEnteStage("closed");
                setEnteError(await albumImportIssue(e));
            } finally {
                setVerifyingPassword(false);
                importingRef.current = false;
                setImporting(false);
            }
        },
        [
            hasBook,
            addEntePhotos,
            requestPassword,
            beginImport,
            setDeliveryDestination,
        ],
    );

    const handleImportEnte = useCallback(
        () =>
            importEnteAlbum(
                enteUrl,
                handoffRef.current
                    ? {
                          ...handoffRef.current.options,
                          linkDeviceToken:
                              handoffRef.current.url === enteUrl.trim()
                                  ? handoffRef.current.options.linkDeviceToken
                                  : undefined,
                      }
                    : { confirmReplacement: true },
            ),
        [enteUrl, importEnteAlbum],
    );

    const handleReplaceBook = useCallback((replace: boolean) => {
        const resolve = replacementResolverRef.current;
        replacementResolverRef.current = null;
        setEnteStage("closed");
        resolve?.(replace);
    }, []);

    const handleSubmitPassword = useCallback(() => {
        const resolve = passwordResolverRef.current;
        if (!resolve) return;
        passwordResolverRef.current = null;
        setVerifyingPassword(true);
        setEntePasswordError(undefined);
        resolve(entePassword);
    }, [entePassword]);

    const handleCancelPassword = useCallback(() => {
        const resolve = passwordResolverRef.current;
        passwordResolverRef.current = null;
        setEnteStage("closed");
        if (resolve) resolve(null);
    }, []);

    const handleFiles = useCallback(
        async (files: FileList | File[]) => {
            if (loading || importingRef.current) return;
            const selected = Array.from(files);
            if (selected.length === 0) return;
            const { supported, unsupported } = splitImageFiles(selected);
            if (supported.length === 0) {
                dismissImport();
                setSkippedPhotos({ unsupported });
                return;
            }

            if (!beginImport()) return;
            retryFilesRef.current = selected;
            try {
                const failed = await addPhotos(supported, { replace: true });
                setSkippedPhotos({ unsupported, failed });
                if (failed.length === supported.length)
                    throw new Error(
                        "These photos couldn't be read. Please choose different image files.",
                    );
                retryFilesRef.current = [];
                setDeliveryDestination(null);
                setDeliveryCheckPending(true);
                setImportCompleted(true);
            } catch (error) {
                setImportError(
                    error instanceof Error
                        ? error.message
                        : "Couldn't import these photos. Please try again.",
                );
            } finally {
                importingRef.current = false;
                setImporting(false);
            }
        },
        [
            loading,
            addPhotos,
            beginImport,
            dismissImport,
            setDeliveryDestination,
        ],
    );

    const retryImport = useCallback(() => {
        if (retryFilesRef.current.length > 0)
            return handleFiles(retryFilesRef.current);
        return handleImportEnte();
    }, [handleFiles, handleImportEnte]);

    const handleDrop = useCallback(
        (e: React.DragEvent) => {
            e.preventDefault();
            setDragOver(false);
            void handleFiles(e.dataTransfer.files);
        },
        [handleFiles],
    );

    const handleDragOver = useCallback((e: React.DragEvent) => {
        if (!e.dataTransfer.types.includes("Files")) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = "copy";
        setDragOver(true);
    }, []);

    const handleDragLeave = useCallback((e: React.DragEvent) => {
        if (
            e.relatedTarget instanceof Node &&
            e.currentTarget.contains(e.relatedTarget)
        )
            return;
        setDragOver(false);
    }, []);

    useEffect(
        () => () => {
            passwordResolverRef.current?.(null);
            passwordResolverRef.current = null;
            replacementResolverRef.current?.(false);
            replacementResolverRef.current = null;
        },
        [],
    );

    const unsupported =
        skipped?.unsupported ??
        (router.pathname === "/app" && !importActive ? skippedOnRestore : []);
    const failed = skipped?.failed ?? [];
    const skippedPhotoNames = [...unsupported, ...failed];

    return {
        fileInputRef,
        dragOver,
        enteStage,
        enteUrl,
        setEnteUrl,
        entePassword,
        setEntePassword,
        entePasswordError,
        verifyingPassword,
        enteError,
        importError,
        skippedPhotoNames,
        skippedPhotoCount: skippedPhotoNames.length,
        hasFailedImports: failed.length > 0,
        setSkippedPhotos,
        clearSkippedPhotos,
        processingPhotos,
        processingProgress: importCompleted
            ? 100
            : processingPhotos
              ? processingProgress
              : 0,
        closeEnteDialog,
        handleImportEnte,
        handleReplaceBook,
        handleSubmitPassword,
        handleCancelPassword,
        handleFiles,
        handleDrop,
        handleDragOver,
        handleDragLeave,
        importActive,
        importCompleted,
        clearImportCompleted,
        deliveryCheckPending,
        dismissDeliveryCheck,
        importing: importing || (importActive && importCompleted),
        dismissImport,
        chooseAnotherAlbum,
        retryImport,
    };
}

const PhotoImportContext = createContext<ReturnType<
    typeof usePhotoImportSession
> | null>(null);

export function PhotoImportProvider({ children }: { children: ReactNode }) {
    const session = usePhotoImportSession();
    return createElement(
        PhotoImportContext.Provider,
        { value: session },
        children,
    );
}

export function usePhotoImport() {
    const session = useContext(PhotoImportContext);
    if (!session)
        throw new Error(
            "usePhotoImport must be used within PhotoImportProvider",
        );
    return session;
}
