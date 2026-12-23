import { useBook, useBookSelector } from "@/context/book";
import {
    albumImportIssue,
    type AlbumImportIssue,
} from "@/lib/ente/import-error";
import type { AlbumSource, PhotosHandoff } from "@/lib/ente/types";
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
type ImportSource = "photos" | "link" | "files";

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
        setDeliveryDestination,
        loading,
    } = useBook(
        "addPhotos",
        "addEntePhotos",
        "processingPhotos",
        "processingProgress",
        "skippedOnRestore",
        "clearSkippedOnRestore",
        "setDeliveryDestination",
        "loading",
    );
    const fileInputRef = useRef<HTMLInputElement>(null);
    const [dragOver, setDragOver] = useState(false);
    const [importError, setImportError] = useState<string | null>(null);
    const [skipped, setSkippedPhotos] = useState<{
        unsupported: string[];
        failed?: string[];
        unreadableCount?: number;
    }>();
    const clearSkippedPhotos = useCallback(() => {
        setSkippedPhotos(undefined);
        if (router.pathname === "/app") clearSkippedOnRestore();
    }, [router.pathname, clearSkippedOnRestore]);
    const [importSource, setImportSource] = useState<ImportSource>();
    const importActive = !!importSource;
    const [importCompleted, setImportCompleted] = useState(false);
    const [deliveryCheckPending, setDeliveryCheckPending] = useState(false);
    const dismissDeliveryCheck = useCallback(
        () => setDeliveryCheckPending(false),
        [],
    );
    useEffect(() => {
        if (importCompleted && hasBook && router.pathname === "/app")
            setImportSource(undefined);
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
    const handoffRef = useRef<AlbumSource | null>(null);
    const [launch, setLaunch] = useState<string | PhotosHandoff>();

    useEffect(() => {
        const readLaunch = () => {
            if (window.location.pathname !== "/app") return;
            const params = new URLSearchParams(window.location.hash.slice(1));
            const code = params.get("code");
            const key = params.get("key");
            const source = code && key ? { code, key } : params.get("album");
            if (!source) return;
            window.history.replaceState(
                { ...window.history.state, as: "/app" },
                "",
                "/app",
            );
            setLaunch(source);
        };
        readLaunch();
        window.addEventListener("hashchange", readLaunch);
        return () => window.removeEventListener("hashchange", readLaunch);
    }, [router.pathname]);

    const beginImport = useCallback(
        (source: ImportSource) => {
            if (loading || importingRef.current) return false;
            importingRef.current = true;
            setImportSource(source);
            setImportCompleted(false);
            setDeliveryCheckPending(false);
            setImporting(true);
            setImportError(null);
            setSkippedPhotos(undefined);
            setEnteError(null);
            setEnteStage("closed");
            if (router.pathname !== "/app") void router.push("/app");
            return true;
        },
        [loading, router],
    );

    const dismissImport = useCallback(() => {
        if (importingRef.current) return;
        setSkippedPhotos(undefined);
        setImportSource(undefined);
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
        setEnteUrl(
            typeof handoffRef.current === "string" ? handoffRef.current : "",
        );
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

    const confirmReplacement = useCallback(
        () =>
            new Promise<boolean>((resolve) => {
                replacementResolverRef.current = resolve;
                setEnteStage("replace");
            }),
        [],
    );

    const importEnteAlbum = useCallback(
        async (source: AlbumSource) => {
            if (!source) {
                setEnteError({
                    message: "Paste the album link first.",
                    canRetry: false,
                });
                return;
            }
            const fromPhotos = typeof source !== "string";
            if (!beginImport(fromPhotos ? "photos" : "link")) return;
            handoffRef.current = source;
            retryFilesRef.current = [];

            try {
                const { openEnteAlbum, listAlbumPhotos } =
                    await import("@/lib/ente/import");
                const album = await openEnteAlbum(source, requestPassword);
                if (fromPhotos) handoffRef.current = album;
                const { files, skippedPhotos, unreadableCount } =
                    await listAlbumPhotos(album);
                setEnteStage("closed");
                setVerifyingPassword(false);
                const skipped = { unsupported: skippedPhotos, unreadableCount };
                if (
                    !files.length &&
                    (skippedPhotos.length || unreadableCount)
                ) {
                    setSkippedPhotos(skipped);
                    setImportSource(undefined);
                    handoffRef.current = null;
                    return;
                }
                if (!files.length)
                    throw new Error(
                        "This album has no photos we can import. Add photos to the album, then try again.",
                    );
                if (hasBook && !(await confirmReplacement())) {
                    setImportSource(undefined);
                    handoffRef.current = null;
                    return;
                }
                const failed = await addEntePhotos(album.credentials, files);
                setSkippedPhotos({ ...skipped, failed });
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
                    setImportSource(undefined);
                    return;
                }
                setEnteStage("closed");
                setEnteError(await albumImportIssue(e, fromPhotos));
            } finally {
                setVerifyingPassword(false);
                importingRef.current = false;
                setImporting(false);
            }
        },
        [
            hasBook,
            confirmReplacement,
            addEntePhotos,
            requestPassword,
            beginImport,
            setDeliveryDestination,
        ],
    );

    useEffect(() => {
        if (router.pathname !== "/app" || loading || importing || !launch)
            return;
        setLaunch(undefined);
        void importEnteAlbum(launch);
    }, [router.pathname, loading, importing, launch, importEnteAlbum]);

    const handleImportEnte = useCallback(async () => {
        const album = enteUrl.trim();
        if (!album || router.pathname === "/app") return importEnteAlbum(album);
        setLaunch(album);
        const fragment = new URLSearchParams({ album });
        if (!(await router.push("/app", `/app#${fragment}`)))
            setLaunch(undefined);
    }, [enteUrl, importEnteAlbum, router]);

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
            const { splitImageFiles } = await import("@/lib/imageFormats");
            const { supported, unsupported } = splitImageFiles(selected);
            if (supported.length === 0) {
                dismissImport();
                setSkippedPhotos({ unsupported });
                return;
            }

            if (!beginImport("files")) return;
            retryFilesRef.current = selected;
            try {
                if (hasBook && !(await confirmReplacement())) {
                    setImportSource(undefined);
                    retryFilesRef.current = [];
                    return;
                }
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
            hasBook,
            confirmReplacement,
            addPhotos,
            beginImport,
            dismissImport,
            setDeliveryDestination,
        ],
    );

    const retryImport = useCallback(() => {
        if (retryFilesRef.current.length > 0)
            return handleFiles(retryFilesRef.current);
        return handoffRef.current
            ? importEnteAlbum(handoffRef.current)
            : undefined;
    }, [handleFiles, importEnteAlbum]);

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
    const unreadableCount = skipped?.unreadableCount ?? 0;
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
        skippedPhotoCount: skippedPhotoNames.length + unreadableCount,
        hasFailedImports: failed.length > 0 || unreadableCount > 0,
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
        importActive: importActive || !!launch,
        fromFiles: importSource === "files",
        fromPhotos: typeof launch === "object" || importSource === "photos",
        importCompleted,
        clearImportCompleted,
        deliveryCheckPending,
        dismissDeliveryCheck,
        importing: !!launch || importing || (importActive && importCompleted),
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
