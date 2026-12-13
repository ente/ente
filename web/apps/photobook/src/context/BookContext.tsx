import RestoreErrorDialog from "@/components/RestoreErrorDialog";
import {
    deleteBookPage,
    insertBookPages,
    removePhotosFromPages,
    reorderBookPages,
    type BookPageEdit,
} from "@/lib/bookPageEdits";
import { makeBlankPage, normalizeBookPages } from "@/lib/bookPages";
import type { DeliveryDestination } from "@/lib/checkout";
import {
    clearAll,
    getAppView,
    getBookState,
    getDeliveryDestination,
    getPhotos,
    getPreview,
    getThumbnail,
    saveAppView,
    saveBookState,
    saveDeliveryDestination,
    savePhotoBlob,
    savePhotos,
    savePreview,
    saveThumbnail,
} from "@/lib/db";
import type { EnteCredentials, EnteFileDescriptor } from "@/lib/ente/types";
import { fillSpread, splitFullSpread, updatePhotoSlot } from "@/lib/fullSpread";
import { clearImageCache } from "@/lib/imageCache";
import { isSupportedImage } from "@/lib/imageFormats";
import {
    createThumbnail,
    extractExifDate,
    normalizeImportedImageBlob,
} from "@/lib/images";
import {
    applyVariant,
    chooseBestVariantKey,
    getVariantPreview,
    getVariantsForCount,
} from "@/lib/layouts";
import {
    availablePhotoSpaces,
    createImportedBookPages,
    normalizeFrontCover,
    photoDestinationError,
    placeGalleryPhoto,
    placeImportedPhotos,
    type AddPhotosOptions,
} from "@/lib/photoPlacement";
import { PreviewCache } from "@/lib/previewCache";
import { constrainTextBlock } from "@/lib/printLayout";
import {
    DEFAULT_PRINT_SELECTION,
    getPrintBinding,
    PRINT_BINDINGS,
} from "@/lib/printProducts";
import type {
    AppView,
    BookPage,
    BookState,
    Photo,
    PhotoOriginalStatus,
    PhotoSlot,
    TextBlock,
} from "@/lib/types";
import React, {
    useCallback,
    useEffect,
    useLayoutEffect,
    useMemo,
    useRef,
    useState,
} from "react";
import { BookContext, createBookStore } from "./book";

const emptyBook: BookState = {
    title: "",
    pages: [],
    currentSpreadIndex: 0,
    printSelection: DEFAULT_PRINT_SELECTION,
};

function isPendingEnteOriginal(photo: Photo): boolean {
    return photo.source === "ente" && photo.originalStatus === "pending";
}

function pagePhotoIds(page: BookPage): string[] {
    return page.slots
        .map((s) => s.photoId)
        .filter((id): id is string => id !== null);
}

function normalizeCoverLayout(state: BookState): BookState {
    if (state.pages.length === 0) return state;
    let pages = normalizeFrontCover(state.pages);

    const cover = pages[0]!;
    const coverIds = pagePhotoIds(cover);
    const hasCoverLayout = getVariantsForCount(1, true).some(
        (variant) => variant.key === cover.layoutVariant,
    );
    if (coverIds.length === 1 && !hasCoverLayout) {
        pages = pages.map((p, i) =>
            i === 0
                ? {
                      ...p,
                      slots: cover.slots
                          .filter((slot) => slot.photoId)
                          .map((slot) => ({
                              ...slot,
                              ...getVariantPreview("1-full")[0],
                          })),
                      layoutVariant: "1-full",
                  }
                : p,
        );
    }

    pages = normalizeBookPages(pages);
    pages = pages.map((page) => {
        const textBlocks = page.textBlocks.map(constrainTextBlock);
        return textBlocks.some((block, i) => block !== page.textBlocks[i])
            ? { ...page, textBlocks }
            : page;
    });

    return pages === state.pages ? state : { ...state, pages };
}

function buildEnteOriginalDownloadJob(
    photo: Photo,
): { credentials: EnteCredentials; descriptor: EnteFileDescriptor } | null {
    const data = photo.enteOriginal;
    if (!data) return null;

    return {
        credentials: {
            downloadOrigin: data.downloadOrigin,
            accessToken: data.accessToken,
            accessTokenJWT: data.accessTokenJWT,
        },
        descriptor: {
            enteFileId: data.enteFileId,
            fileKey: data.fileKey,
            mediaKind: data.mediaKind,
            thumbnailDecryptionHeader: "",
            fileDecryptionHeader: data.fileDecryptionHeader,
            fileName: photo.fileName,
            dateTaken: photo.dateTaken,
            width: photo.width,
            height: photo.height,
        },
    };
}

export function BookProvider({ children }: { children: React.ReactNode }) {
    const [appView, setAppViewState] = useState<AppView>("edit");
    const [loading, setLoading] = useState(true);
    const [restoreFailed, setRestoreFailed] = useState(false);
    const [skippedOnRestore, setSkippedOnRestore] = useState<string[]>([]);
    const clearSkippedOnRestore = useCallback(
        () => setSkippedOnRestore([]),
        [],
    );
    const [deliveryDestination, setDeliveryDestination] =
        useState<DeliveryDestination | null>(null);
    const [photos, setPhotos] = useState<Photo[]>([]);
    const photosRef = useRef<Photo[]>(photos);
    photosRef.current = photos;
    const getPhoto = useCallback(
        (id: string) => photosRef.current.find((photo) => photo.id === id),
        [],
    );
    const [thumbnailUrls, setThumbnailUrls] = useState<Map<string, string>>(
        new Map(),
    );
    const thumbnailUrlsRef = useRef<Map<string, string>>(thumbnailUrls);
    thumbnailUrlsRef.current = thumbnailUrls;
    const [previewUrls, setPreviewUrls] = useState<Map<string, string>>(
        new Map(),
    );
    const [previews] = useState(
        () => new PreviewCache(getPreview, setPreviewUrls),
    );
    const [book, setBookRaw] = useState<BookState>(emptyBook);
    const [lastSave, setLastSave] = useState<{
        book: BookState;
        photos: Photo[];
        succeeded: boolean;
    } | null>(null);
    const [currentSpreadIndex, setCurrentSpreadIndex] = useState(0);
    const resettingRef = useRef(false);
    const isResetting = useCallback(() => resettingRef.current, []);
    const saveTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
    const autosaveRef = useRef<Promise<unknown>>(Promise.resolve());
    const originalWritesRef = useRef<Set<Promise<unknown>>>(new Set());

    useEffect(() => {
        return () => {
            thumbnailUrlsRef.current.forEach((url) => URL.revokeObjectURL(url));
            previews.clear();
        };
    }, [previews]);

    const undoStackRef = useRef<BookState[]>([]);
    const redoStackRef = useRef<BookState[]>([]);
    const [canUndo, setCanUndo] = useState(false);
    const [canRedo, setCanRedo] = useState(false);
    const [spreadPageNotice, setSpreadPageNotice] = useState(0);
    const clearSpreadPageNotice = useCallback(() => setSpreadPageNotice(0), []);
    const MAX_HISTORY = 50;

    const setBook: React.Dispatch<React.SetStateAction<BookState>> =
        useCallback((action) => {
            setBookRaw((prev) => {
                undoStackRef.current = [
                    ...undoStackRef.current.slice(-(MAX_HISTORY - 1)),
                    prev,
                ];
                redoStackRef.current = [];
                const next =
                    typeof action === "function" ? action(prev) : action;
                const pages = normalizeBookPages(
                    normalizeFrontCover(next.pages),
                );
                return pages === next.pages ? next : { ...next, pages };
            });
            setCanUndo(true);
            setCanRedo(false);
        }, []);

    const undo = useCallback(() => {
        if (undoStackRef.current.length === 0) return;
        setSpreadPageNotice(0);
        setBookRaw((current) => {
            const prev = undoStackRef.current.pop()!;
            redoStackRef.current = [...redoStackRef.current, current];
            setCanUndo(undoStackRef.current.length > 0);
            setCanRedo(true);
            return normalizeCoverLayout(prev);
        });
    }, []);

    const redo = useCallback(() => {
        if (redoStackRef.current.length === 0) return;
        setSpreadPageNotice(0);
        setBookRaw((current) => {
            const next = redoStackRef.current.pop()!;
            undoStackRef.current = [...undoStackRef.current, current];
            setCanUndo(true);
            setCanRedo(redoStackRef.current.length > 0);
            return normalizeCoverLayout(next);
        });
    }, []);
    const photoUrls = useMemo(() => {
        if (previewUrls.size === 0) return thumbnailUrls;
        const merged = new Map(thumbnailUrls);
        for (const [id, url] of previewUrls) {
            merged.set(id, url);
        }
        return merged;
    }, [thumbnailUrls, previewUrls]);

    const retainPreviews = useCallback(
        (photoIds: string[]) => previews.retain(photoIds),
        [previews],
    );

    const [processingPhotos, setProcessingPhotos] = useState(false);
    const [processingProgress, setProcessingProgress] = useState(0);
    const blockedEntePhotos = useMemo(() => {
        const placedPhotoIds = new Set(book.pages.flatMap(pagePhotoIds));
        return photos.filter(
            (photo) =>
                photo.source === "ente" &&
                photo.originalStatus !== "ready" &&
                placedPhotoIds.has(photo.id),
        );
    }, [book.pages, photos]);
    const activeEnteOriginalDownloadsRef = useRef<Set<string>>(new Set());
    const enteOriginalWaitersRef = useRef<Map<string, (() => void)[]>>(
        new Map(),
    );
    useEffect(() => {
        if (
            loading ||
            restoreFailed ||
            skippedOnRestore.length > 0 ||
            processingPhotos ||
            resettingRef.current
        )
            return;
        const saveTimeout = setTimeout(() => {
            saveTimeoutRef.current = null;
            autosaveRef.current = autosaveRef.current
                .then(() =>
                    Promise.all([
                        saveBookState({ ...book, currentSpreadIndex }),
                        savePhotos(photos),
                        saveAppView(appView),
                        saveDeliveryDestination(deliveryDestination),
                    ]),
                )
                .then(() => setLastSave({ book, photos, succeeded: true }))
                .catch((error: unknown) => {
                    setLastSave({ book, photos, succeeded: false });
                    console.error("Failed to save photobook", error);
                });
        }, 500);
        saveTimeoutRef.current = saveTimeout;

        return () => clearTimeout(saveTimeout);
    }, [
        book,
        photos,
        appView,
        deliveryDestination,
        currentSpreadIndex,
        loading,
        restoreFailed,
        skippedOnRestore.length,
        processingPhotos,
    ]);

    useEffect(() => {
        void (async () => {
            try {
                const [savedView, savedPhotos, savedBook, savedDestination] =
                    await Promise.all([
                        getAppView(),
                        getPhotos(),
                        getBookState(),
                        getDeliveryDestination(),
                    ]);
                setDeliveryDestination(savedDestination);

                if (savedBook?.pages.length === 0 && savedView === "edit") {
                    setBookRaw(emptyBook);
                    setAppViewState("edit");
                } else if (savedPhotos && savedBook) {
                    const skipped = new Map<string, string>();
                    const restoredPhotos: Photo[] = [];
                    for (const photo of savedPhotos) {
                        if (
                            photo.source === "ente" &&
                            photo.originalStatus !== "ready" &&
                            photo.enteOriginal?.mediaKind === "image" &&
                            !isSupportedImage(photo.fileName)
                        )
                            skipped.set(photo.id, photo.fileName);
                        else restoredPhotos.push(photo);
                    }
                    if (skipped.size) {
                        savedBook.pages = removePhotosFromPages(
                            savedBook.pages,
                            new Set(skipped.keys()),
                        );
                        setSkippedOnRestore([...skipped.values()]);
                    }
                    await document.fonts.ready;
                    const thumbUrls = new Map<string, string>();

                    await Promise.all(
                        restoredPhotos.map(async (photo) => {
                            const thumb = await getThumbnail(photo.id);
                            if (thumb) {
                                thumbUrls.set(
                                    photo.id,
                                    URL.createObjectURL(thumb),
                                );
                            }
                        }),
                    );

                    setPhotos(restoredPhotos);
                    setThumbnailUrls(thumbUrls);
                    const savedBinding = getPrintBinding(
                        savedBook.printSelection,
                    );
                    const restoredBook = normalizeCoverLayout({
                        ...savedBook,
                        title: savedBook.title ?? emptyBook.title,
                        printSelection:
                            savedBinding &&
                            PRINT_BINDINGS.includes(savedBinding)
                                ? savedBook.printSelection
                                : DEFAULT_PRINT_SELECTION,
                    });
                    setBookRaw(restoredBook);
                    setLastSave({
                        book: restoredBook,
                        photos: savedPhotos,
                        succeeded: true,
                    });
                    setCurrentSpreadIndex(savedBook.currentSpreadIndex);

                    if (savedView === "edit" || savedView === "results") {
                        setAppViewState(savedView);
                    }
                }
            } catch (e) {
                console.error("Failed to restore session:", e);
                setRestoreFailed(true);
            } finally {
                setLoading(false);
            }
        })();
    }, []);

    const setAppView = useCallback((view: AppView) => {
        setAppViewState(view);
    }, []);

    const progressRef = useRef(0);
    const rafRef = useRef<number>(0);

    const addPhotos = useCallback(
        async (files: File[], options: AddPhotosOptions = {}) => {
            const replace = options.replace ?? false;
            const destination = options.destination ?? { kind: "end" as const };
            if (!replace) {
                const error = photoDestinationError(
                    book.pages,
                    destination,
                    files.length,
                );
                if (error) throw new Error(error);
            }
            setProcessingPhotos(true);
            progressRef.current = 0;
            setProcessingProgress(0);

            try {
                if (replace) {
                    thumbnailUrls.forEach((url) => URL.revokeObjectURL(url));
                    previews.clear();
                    clearImageCache();
                    await clearAll();
                }

                const newPhotos: Photo[] = [];
                const newThumbUrls = replace
                    ? new Map<string, string>()
                    : new Map(thumbnailUrls);

                const scheduleProgressUpdate = (value: number) => {
                    progressRef.current = value;
                    if (!rafRef.current) {
                        rafRef.current = requestAnimationFrame(() => {
                            rafRef.current = 0;
                            setProcessingProgress(progressRef.current);
                        });
                    }
                };

                interface PhotoResult {
                    photo: Photo;
                    thumbUrl: string;
                }
                const results: (PhotoResult | null)[] = Array.from(
                    { length: files.length },
                    () => null,
                );
                let completed = 0;

                const processPhoto = async (file: File, index: number) => {
                    try {
                        const blob = await normalizeImportedImageBlob(
                            file,
                            file.name,
                        );
                        const tempUrl = URL.createObjectURL(blob);
                        let img: HTMLImageElement;
                        try {
                            img = await loadImage(tempUrl);
                        } finally {
                            URL.revokeObjectURL(tempUrl);
                        }
                        const dateTaken = await extractExifDate(file);
                        const thumb = await createThumbnail(img, 256);
                        const preview = await createThumbnail(img, 1080);
                        const photo: Photo = {
                            id: crypto.randomUUID(),
                            fileName: file.name,
                            width: img.naturalWidth,
                            height: img.naturalHeight,
                            dateTaken:
                                dateTaken || file.lastModified || Date.now(),
                            source: "local",
                            originalStatus: "ready",
                        };
                        await savePhotoBlob(photo.id, blob);
                        await saveThumbnail(photo.id, thumb);
                        await savePreview(photo.id, preview);
                        results[index] = {
                            photo,
                            thumbUrl: URL.createObjectURL(thumb),
                        };
                    } catch (error) {
                        console.warn(
                            "Photo import failed for",
                            file.name,
                            error,
                        );
                    } finally {
                        completed++;
                        scheduleProgressUpdate(
                            Math.round((completed / files.length) * 100),
                        );
                    }
                };

                const CONCURRENCY = 6;
                const taskQueue = files.map((f, i) => () => processPhoto(f, i));
                const workers = Array.from(
                    { length: Math.min(CONCURRENCY, files.length) },
                    async () => {
                        while (taskQueue.length > 0) {
                            const task = taskQueue.shift()!;
                            await task();
                        }
                    },
                );
                await Promise.all(workers);

                const failed: string[] = [];
                for (const [index, result] of results.entries()) {
                    if (result) {
                        newThumbUrls.set(result.photo.id, result.thumbUrl);
                        newPhotos.push(result.photo);
                    } else failed.push(files[index]!.name);
                }

                if (rafRef.current) {
                    cancelAnimationFrame(rafRef.current);
                    rafRef.current = 0;
                }
                setProcessingProgress(100);

                if (newPhotos.length === 0) return failed;

                const allPhotos = replace
                    ? newPhotos
                    : [...photos, ...newPhotos];
                const nextPages = replace
                    ? createImportedBookPages(newPhotos)
                    : placeImportedPhotos(
                          book.pages,
                          allPhotos,
                          newPhotos,
                          destination,
                          setSpreadPageNotice,
                      );
                const destinationIndex = replace
                    ? 0
                    : destination.kind === "page"
                      ? nextPages.findIndex(
                            (page) => page.id === destination.pageId,
                        )
                      : Math.max(0, book.pages.length - 1);
                setPhotos(allPhotos);
                setThumbnailUrls(newThumbUrls);

                if (replace) {
                    setSkippedOnRestore([]);
                    setBookRaw({ ...emptyBook, pages: nextPages });
                    undoStackRef.current = [];
                    redoStackRef.current = [];
                    setCanUndo(false);
                    setCanRedo(false);
                    setCurrentSpreadIndex(0);
                } else if (destination.kind !== "gallery") {
                    setBook((prev) => ({ ...prev, pages: nextPages }));
                    setCurrentSpreadIndex(destinationIndex);
                }

                if (replace || destination.kind !== "gallery") {
                    setAppViewState("edit");
                }
                return failed;
            } finally {
                if (rafRef.current) {
                    cancelAnimationFrame(rafRef.current);
                    rafRef.current = 0;
                }
                setProcessingPhotos(false);
            }
        },
        [book.pages, thumbnailUrls, previews, photos, setBook],
    );

    const markEnteOriginalDone = useCallback(
        (
            photoId: string,
            status: PhotoOriginalStatus,
            originalError?: string,
        ) => {
            photosRef.current = photosRef.current.map((photo) => {
                if (photo.id !== photoId || photo.source !== "ente") {
                    return photo;
                }

                const next: Photo = {
                    ...photo,
                    originalStatus: status,
                    originalError,
                };
                if (status === "ready") {
                    next.enteOriginal = undefined;
                }
                return next;
            });
            setPhotos(photosRef.current);
            const waiters = enteOriginalWaitersRef.current.get(photoId);
            if (waiters) {
                enteOriginalWaitersRef.current.delete(photoId);
                for (const w of waiters) w();
            }
        },
        [],
    );

    const startEnteOriginalDownloads = useCallback(
        async (photoIds: string[]) => {
            const entries = photoIds
                .map((photoId) => {
                    const photo = photosRef.current.find(
                        (candidate) => candidate.id === photoId,
                    );
                    if (!photo || !isPendingEnteOriginal(photo)) {
                        return null;
                    }
                    const job = buildEnteOriginalDownloadJob(photo);
                    if (!job) {
                        activeEnteOriginalDownloadsRef.current.delete(photoId);
                        markEnteOriginalDone(
                            photoId,
                            "failed",
                            "Missing Ente download metadata.",
                        );
                        return null;
                    }
                    return { photoId, fileName: photo.fileName, ...job };
                })
                .filter(
                    (
                        entry,
                    ): entry is {
                        photoId: string;
                        fileName: string;
                        credentials: EnteCredentials;
                        descriptor: EnteFileDescriptor;
                    } => entry !== null,
                );

            const CONCURRENCY = 3;
            let cursor = 0;
            const workers = Array.from(
                { length: Math.min(CONCURRENCY, entries.length) },
                async () => {
                    while (cursor < entries.length) {
                        const i = cursor++;
                        const { photoId, fileName, credentials, descriptor } =
                            entries[i]!;
                        try {
                            if (
                                isResetting() ||
                                !photosRef.current.some(
                                    (photo) => photo.id === photoId,
                                )
                            )
                                continue;
                            const {
                                fetchAndDecryptOriginal,
                                extractRenderableImage,
                            } = await import("@/lib/ente/import");
                            const blob = await fetchAndDecryptOriginal(
                                credentials,
                                descriptor,
                            );
                            const renderable = await extractRenderableImage(
                                descriptor,
                                blob,
                            );
                            const normalizedBlob =
                                await normalizeImportedImageBlob(
                                    renderable.blob,
                                    renderable.fileName,
                                );
                            const normalizedUrl =
                                URL.createObjectURL(normalizedBlob);
                            let previewBlob: Blob;
                            try {
                                const img = await loadImage(normalizedUrl);
                                previewBlob = await createThumbnail(img, 1080);
                            } finally {
                                URL.revokeObjectURL(normalizedUrl);
                            }
                            const currentPhoto = photosRef.current.find(
                                (candidate) => candidate.id === photoId,
                            );
                            if (
                                isResetting() ||
                                !currentPhoto ||
                                !isPendingEnteOriginal(currentPhoto)
                            ) {
                                continue;
                            }
                            const write = Promise.all([
                                savePhotoBlob(photoId, normalizedBlob),
                                savePreview(photoId, previewBlob),
                            ]);
                            originalWritesRef.current.add(write);
                            try {
                                await write;
                            } finally {
                                originalWritesRef.current.delete(write);
                            }
                            if (
                                isResetting() ||
                                !photosRef.current.some(
                                    (photo) => photo.id === photoId,
                                )
                            )
                                continue;
                            previews.refresh(photoId, previewBlob);
                            markEnteOriginalDone(photoId, "ready");
                        } catch (e) {
                            const currentPhoto = photosRef.current.find(
                                (candidate) => candidate.id === photoId,
                            );
                            if (
                                !resettingRef.current &&
                                currentPhoto &&
                                isPendingEnteOriginal(currentPhoto)
                            ) {
                                const message =
                                    e instanceof Error
                                        ? e.message
                                        : "Failed to prepare the original photo.";
                                console.warn(
                                    `Ente: failed to download original for "${fileName}"`,
                                    e,
                                );
                                markEnteOriginalDone(
                                    photoId,
                                    "failed",
                                    message,
                                );
                            }
                        } finally {
                            activeEnteOriginalDownloadsRef.current.delete(
                                photoId,
                            );
                        }
                    }
                },
            );
            await Promise.all(workers);
        },
        [markEnteOriginalDone, isResetting, previews],
    );

    const addEntePhotos = useCallback(
        async (credentials: EnteCredentials, files: EnteFileDescriptor[]) => {
            setProcessingPhotos(true);
            progressRef.current = 0;
            setProcessingProgress(0);

            let fetchAndDecryptThumbnail: (typeof import("@/lib/ente/import"))["fetchAndDecryptThumbnail"];
            try {
                const enteImport = await import("@/lib/ente/import");
                fetchAndDecryptThumbnail = enteImport.fetchAndDecryptThumbnail;
                thumbnailUrlsRef.current.forEach((url) =>
                    URL.revokeObjectURL(url),
                );
                previews.clear();
                clearImageCache();
                await clearAll();
                activeEnteOriginalDownloadsRef.current.clear();
                enteOriginalWaitersRef.current = new Map();
            } catch (e) {
                setProcessingPhotos(false);
                throw e;
            }

            interface ThumbResult {
                photo: Photo;
                thumbUrl: string;
            }
            const thumbResults: (ThumbResult | null)[] = Array.from(
                { length: files.length },
                () => null,
            );
            let completed = 0;

            const scheduleProgressUpdate = (value: number) => {
                progressRef.current = value;
                if (!rafRef.current) {
                    rafRef.current = requestAnimationFrame(() => {
                        rafRef.current = 0;
                        setProcessingProgress(progressRef.current);
                    });
                }
            };

            const processOne = async (index: number) => {
                const descriptor = files[index]!;
                try {
                    const thumbBlob = await fetchAndDecryptThumbnail(
                        credentials,
                        descriptor,
                    );

                    let width = descriptor.width;
                    let height = descriptor.height;
                    if (!width || !height) {
                        const tempUrl = URL.createObjectURL(thumbBlob);
                        try {
                            const img = await loadImage(tempUrl);
                            width = img.naturalWidth;
                            height = img.naturalHeight;
                        } finally {
                            URL.revokeObjectURL(tempUrl);
                        }
                    }

                    const photoId = crypto.randomUUID();
                    const photo: Photo = {
                        id: photoId,
                        fileName: descriptor.fileName,
                        width,
                        height,
                        dateTaken: descriptor.dateTaken,
                        source: "ente",
                        originalStatus: "pending",
                        enteOriginal: {
                            downloadOrigin: credentials.downloadOrigin,
                            accessToken: credentials.accessToken,
                            accessTokenJWT: credentials.accessTokenJWT,
                            enteFileId: descriptor.enteFileId,
                            mediaKind: descriptor.mediaKind,
                            fileKey: descriptor.fileKey,
                            fileDecryptionHeader:
                                descriptor.fileDecryptionHeader,
                        },
                    };

                    await Promise.all([
                        saveThumbnail(photoId, thumbBlob),
                        savePreview(photoId, thumbBlob),
                    ]);

                    thumbResults[index] = {
                        photo,
                        thumbUrl: URL.createObjectURL(thumbBlob),
                    };
                } catch (e) {
                    console.warn(
                        `Ente: failed to prepare "${descriptor.fileName}"`,
                        e,
                    );
                } finally {
                    completed++;
                    scheduleProgressUpdate(
                        Math.round((completed / files.length) * 100),
                    );
                }
            };

            const THUMB_CONCURRENCY = 6;
            let cursor = 0;
            const workers = Array.from(
                { length: Math.min(THUMB_CONCURRENCY, files.length) },
                async () => {
                    while (cursor < files.length) {
                        const i = cursor++;
                        await processOne(i);
                    }
                },
            );
            await Promise.all(workers);

            if (rafRef.current) {
                cancelAnimationFrame(rafRef.current);
                rafRef.current = 0;
            }
            setProcessingProgress(100);

            const successful = thumbResults.filter(
                (r): r is ThumbResult => r !== null,
            );
            const failed = files
                .filter((_, index) => !thumbResults[index])
                .map((file) => file.fileName);
            successful.sort((a, b) => a.photo.dateTaken - b.photo.dateTaken);

            if (successful.length === 0) {
                setProcessingPhotos(false);
                return failed;
            }

            const newPhotos: Photo[] = successful.map((r) => r.photo);
            const newThumbUrls = new Map<string, string>();
            for (const r of successful) {
                newThumbUrls.set(r.photo.id, r.thumbUrl);
            }

            const pages = createImportedBookPages(newPhotos);
            setSkippedOnRestore([]);
            setPhotos(newPhotos);
            setThumbnailUrls(newThumbUrls);
            setBookRaw({ ...emptyBook, pages });
            undoStackRef.current = [];
            redoStackRef.current = [];
            setCanUndo(false);
            setCanRedo(false);
            setCurrentSpreadIndex(0);

            setProcessingPhotos(false);
            setAppViewState("edit");
            return failed;
        },
        [previews],
    );

    const waitForEnteOriginals = useCallback(
        async (
            photoIds: string[],
            onProgress?: (done: number, total: number) => void,
        ) => {
            const requested = new Set(photoIds);
            const pending = photosRef.current.filter(
                (photo) =>
                    requested.has(photo.id) &&
                    photo.source === "ente" &&
                    photo.originalStatus !== "ready",
            );
            if (pending.length === 0) return true;
            const failedIds = new Set(
                pending
                    .filter((photo) => photo.originalStatus === "failed")
                    .map((photo) => photo.id),
            );
            if (failedIds.size > 0) {
                photosRef.current = photosRef.current.map((photo) =>
                    failedIds.has(photo.id)
                        ? {
                              ...photo,
                              originalStatus: "pending",
                              originalError: undefined,
                          }
                        : photo,
                );
                setPhotos(photosRef.current);
            }
            const total = pending.length;
            let done = 0;
            onProgress?.(done, total);
            await Promise.all(
                pending.map(
                    ({ id }) =>
                        new Promise<void>((resolve) => {
                            const existing =
                                enteOriginalWaitersRef.current.get(id) ?? [];
                            existing.push(() => {
                                done++;
                                onProgress?.(done, total);
                                resolve();
                            });
                            enteOriginalWaitersRef.current.set(id, existing);
                        }),
                ),
            );
            return pending.every(
                ({ id }) =>
                    photosRef.current.find((photo) => photo.id === id)
                        ?.originalStatus === "ready",
            );
        },
        [],
    );

    useEffect(() => {
        if (loading || processingPhotos) return;

        const queue = blockedEntePhotos
            .filter(
                (photo) =>
                    isPendingEnteOriginal(photo) &&
                    !activeEnteOriginalDownloadsRef.current.has(photo.id),
            )
            .map((photo) => photo.id);

        if (queue.length === 0) return;

        queue.forEach((photoId) =>
            activeEnteOriginalDownloadsRef.current.add(photoId),
        );
        void startEnteOriginalDownloads(queue);
    }, [
        blockedEntePhotos,
        loading,
        processingPhotos,
        startEnteOriginalDownloads,
    ]);

    const editBookPages = useCallback(
        (edit: (pages: BookPage[]) => BookPageEdit) => {
            setBook((prev) => {
                const { pages, spreadPaddingCount } = edit(prev.pages);
                if (spreadPaddingCount > 0)
                    setSpreadPageNotice(spreadPaddingCount);
                return pages === prev.pages ? prev : { ...prev, pages };
            });
        },
        [setBook],
    );

    const addPage = useCallback(
        (afterIndex?: number, count = 1) => {
            const newPage = makeBlankPage();
            editBookPages((pages) =>
                insertBookPages(pages, newPage, afterIndex, count),
            );
            return newPage.id;
        },
        [editBookPages],
    );

    const removePage = useCallback(
        (pageId: string) => {
            editBookPages((pages) => deleteBookPage(pages, pageId));
        },
        [editBookPages],
    );

    const reorderPages = useCallback(
        (fromIndex: number, toIndex: number) => {
            editBookPages((pages) =>
                reorderBookPages(pages, fromIndex, toIndex),
            );
        },
        [editBookPages],
    );

    const updatePage = useCallback(
        (pageId: string, updates: Partial<BookPage>) => {
            setBook((prev) => ({
                ...prev,
                pages: prev.pages.map((p) =>
                    p.id === pageId ? { ...p, ...updates } : p,
                ),
            }));
        },
        [setBook],
    );

    const updateSlot = useCallback(
        (pageId: string, slotId: string, updates: Partial<PhotoSlot>) => {
            setBook((prev) => ({
                ...prev,
                pages: updatePhotoSlot(prev.pages, pageId, slotId, updates),
            }));
        },
        [setBook],
    );

    const removeSlot = useCallback(
        (pageId: string, slotId: string) => {
            setBook((prev) => {
                const page = prev.pages.find((p) => p.id === pageId);
                if (!page) return prev;

                const spread = page.slots.find(
                    (slot) => slot.id === slotId,
                )?.spread;
                if (spread) {
                    return {
                        ...prev,
                        pages: prev.pages.map((p) =>
                            p.slots[0]?.spread?.sourcePageId ===
                            spread.sourcePageId
                                ? { ...p, slots: [], layoutVariant: undefined }
                                : p,
                        ),
                    };
                }

                const remainingSlots = page.slots.filter(
                    (s) => s.id !== slotId && s.photoId,
                );
                const remainingPhotos = remainingSlots.map((s) => s.photoId!);

                if (remainingPhotos.length === 0) {
                    return {
                        ...prev,
                        pages: prev.pages.map((p) =>
                            p.id === pageId
                                ? { ...p, slots: [], layoutVariant: undefined }
                                : p,
                        ),
                    };
                }

                const isCoverPage = prev.pages[0]?.id === pageId;
                let variantKey: string | undefined;
                if (remainingPhotos.length === 1 && isCoverPage) {
                    variantKey = "1-full";
                } else {
                    variantKey = getVariantsForCount(remainingPhotos.length)[0]
                        ?.key;
                }
                if (!variantKey) {
                    return {
                        ...prev,
                        pages: prev.pages.map((p) =>
                            p.id === pageId
                                ? {
                                      ...p,
                                      slots: p.slots.filter(
                                          (s) => s.id !== slotId,
                                      ),
                                  }
                                : p,
                        ),
                    };
                }

                const newSlots = applyVariant(variantKey, remainingPhotos).map(
                    (slot, index) => ({
                        ...slot,
                        rotation: remainingSlots[index]!.rotation ?? 0,
                    }),
                );

                return {
                    ...prev,
                    pages: prev.pages.map((p) =>
                        p.id === pageId
                            ? {
                                  ...p,
                                  slots: newSlots,
                                  layoutVariant: variantKey,
                              }
                            : p,
                    ),
                };
            });
        },
        [setBook],
    );

    const swapPhotos = useCallback(
        (
            fromPageId: string,
            fromSlotId: string,
            toPageId: string,
            toSlotId: string,
        ) => {
            setBook((prev) => {
                if (
                    toPageId === prev.pages.at(-1)?.id ||
                    fromPageId === prev.pages.at(-1)?.id
                )
                    return prev;
                let pages = prev.pages.map((p) => ({
                    ...p,
                    slots: p.slots.map((s) => {
                        if (p.id === fromPageId && s.id === fromSlotId) {
                            return { ...s };
                        }
                        if (p.id === toPageId && s.id === toSlotId) {
                            return { ...s };
                        }
                        return s;
                    }),
                }));

                let fromSlot: PhotoSlot | undefined;
                let toSlot: PhotoSlot | undefined;

                for (const page of pages) {
                    for (const slot of page.slots) {
                        if (page.id === fromPageId && slot.id === fromSlotId)
                            fromSlot = slot;
                        if (page.id === toPageId && slot.id === toSlotId)
                            toSlot = slot;
                    }
                }

                if (fromSlot && toSlot) {
                    const tempPhotoId = fromSlot.photoId;
                    const tempRotation = fromSlot.rotation;
                    fromSlot.photoId = toSlot.photoId;
                    fromSlot.rotation = toSlot.rotation;
                    toSlot.photoId = tempPhotoId;
                    toSlot.rotation = tempRotation;
                    pages = updatePhotoSlot(pages, fromPageId, fromSlotId, {
                        photoId: fromSlot.photoId,
                        rotation: fromSlot.rotation,
                    });
                    pages = updatePhotoSlot(pages, toPageId, toSlotId, {
                        photoId: toSlot.photoId,
                        rotation: toSlot.rotation,
                    });
                }

                return { ...prev, pages };
            });
        },
        [setBook],
    );

    const movePhotoToPage = useCallback(
        (fromPageId: string, fromSlotId: string, toPageId: string) => {
            setBook((prev) => {
                if (toPageId === prev.pages.at(-1)?.id) return prev;
                const fromPage = prev.pages.find((p) => p.id === fromPageId);
                const toPage = prev.pages.find((p) => p.id === toPageId);
                if (!fromPage || !toPage || fromPageId === toPageId)
                    return prev;
                if (
                    availablePhotoSpaces(
                        toPage,
                        prev.pages[0]?.id === toPageId,
                    ) === 0
                )
                    return prev;

                const fromSlot = fromPage.slots.find(
                    (s) => s.id === fromSlotId,
                );
                if (!fromSlot?.photoId) return prev;

                const sourceSlots = fromPage.slots.filter(
                    (slot) => slot.id !== fromSlotId && slot.photoId,
                );
                const targetSlots = [
                    ...toPage.slots.filter((slot) => slot.photoId),
                    fromSlot,
                ];

                if (targetSlots.length > 4) return prev;

                const makePhotoStub = (photoId: string): Photo => {
                    const photo = photosRef.current.find(
                        (p) => p.id === photoId,
                    );
                    return (
                        photo || {
                            id: photoId,
                            fileName: "",
                            width: 1,
                            height: 1,
                            dateTaken: 0,
                        }
                    );
                };

                const newPages = prev.pages.map((p, pIdx) => {
                    if (p.id !== fromPageId && p.id !== toPageId) return p;
                    const slots =
                        p.id === fromPageId ? sourceSlots : targetSlots;
                    if (slots.length === 0)
                        return { ...p, slots: [], layoutVariant: undefined };
                    const photoIds = slots.map((slot) => slot.photoId!);
                    const layoutVariant =
                        pIdx === 0 && slots.length === 1
                            ? "1-full"
                            : chooseBestVariantKey(photoIds.map(makePhotoStub));
                    return {
                        ...p,
                        slots: applyVariant(layoutVariant, photoIds).map(
                            (slot, index) => ({
                                ...slot,
                                rotation: slots[index]!.rotation ?? 0,
                            }),
                        ),
                        layoutVariant,
                    };
                });

                return { ...prev, pages: newPages };
            });
        },
        [setBook],
    );

    const addPhotoToPage = useCallback(
        (photoId: string, pageId: string, slotId?: string) => {
            setBook((prev) => ({
                ...prev,
                pages: placeGalleryPhoto(
                    prev.pages,
                    photosRef.current,
                    photoId,
                    pageId,
                    slotId,
                ),
            }));
        },
        [setBook],
    );

    const setPageLayout = useCallback(
        (pageId: string, variantKey: string) => {
            setBook((prev) => {
                if (variantKey === "1-spread")
                    return { ...prev, pages: fillSpread(prev.pages, pageId) };
                if (pageId === prev.pages.at(-1)?.id) return prev;
                const sourceId =
                    prev.pages.find((p) => p.id === pageId)?.slots[0]?.spread
                        ?.sourcePageId ?? pageId;
                const pages = splitFullSpread(prev.pages, pageId);
                const page = pages.find((p) => p.id === sourceId);
                if (!page) return prev;
                const photoSlots = page.slots.filter((slot) => slot.photoId);
                const photoIds = photoSlots.map((slot) => slot.photoId!);
                if (
                    pageId === prev.pages[0]?.id &&
                    getVariantPreview(variantKey).length !== 1
                )
                    return prev;
                const newSlots = applyVariant(variantKey, photoIds).map(
                    (slot, index) => ({
                        ...slot,
                        rotation: photoSlots[index]?.rotation ?? 0,
                    }),
                );
                if (newSlots.length === 0) return prev;
                return {
                    ...prev,
                    pages: pages.map((p) =>
                        p.id === sourceId
                            ? {
                                  ...p,
                                  slots: newSlots,
                                  layoutVariant: variantKey,
                              }
                            : p,
                    ),
                };
            });
        },
        [setBook],
    );

    const addTextBlock = useCallback(
        (pageId: string): TextBlock => {
            const block: TextBlock = constrainTextBlock({
                id: crypto.randomUUID(),
                text: "",
                x: 50,
                y: 40,
                width: 45,
                height: 15,
                style: "body",
                alignment: "right",
                color: "#555555",
                rotation: 0,
                fontSize: 2.5,
            });
            setBook((prev) => ({
                ...prev,
                pages: prev.pages.map((p) =>
                    p.id === pageId
                        ? { ...p, textBlocks: [...p.textBlocks, block] }
                        : p,
                ),
            }));
            return block;
        },
        [setBook],
    );

    const updateTextBlock = useCallback(
        (pageId: string, blockId: string, updates: Partial<TextBlock>) => {
            setBook((prev) => ({
                ...prev,
                pages: prev.pages.map((p) =>
                    p.id === pageId
                        ? {
                              ...p,
                              textBlocks: p.textBlocks.map((t) =>
                                  t.id === blockId
                                      ? constrainTextBlock({ ...t, ...updates })
                                      : t,
                              ),
                          }
                        : p,
                ),
            }));
        },
        [setBook],
    );

    const removeTextBlock = useCallback(
        (pageId: string, blockId: string) => {
            setBook((prev) => ({
                ...prev,
                pages: prev.pages.map((p) =>
                    p.id === pageId
                        ? {
                              ...p,
                              textBlocks: p.textBlocks.filter(
                                  (t) => t.id !== blockId,
                              ),
                          }
                        : p,
                ),
            }));
        },
        [setBook],
    );

    const startOver = useCallback(async () => {
        resettingRef.current = true;
        if (saveTimeoutRef.current !== null)
            clearTimeout(saveTimeoutRef.current);
        saveTimeoutRef.current = null;
        try {
            await Promise.allSettled([
                autosaveRef.current,
                ...originalWritesRef.current,
            ]);
            await clearAll();
            thumbnailUrlsRef.current.forEach((url) => URL.revokeObjectURL(url));
            previews.clear();
            clearImageCache();

            photosRef.current = [];
            setPhotos([]);
            setThumbnailUrls(new Map());
            setBookRaw(emptyBook);
            setDeliveryDestination(null);
            undoStackRef.current = [];
            redoStackRef.current = [];
            setCanUndo(false);
            setCanRedo(false);
            setCurrentSpreadIndex(0);
            setSkippedOnRestore([]);
            setSpreadPageNotice(0);
            setAppViewState("edit");
            activeEnteOriginalDownloadsRef.current.clear();
            enteOriginalWaitersRef.current.forEach((waiters) =>
                waiters.forEach((resolve) => resolve()),
            );
            enteOriginalWaitersRef.current = new Map();
        } catch (error) {
            setPhotos((current) => [...current]);
            throw error;
        } finally {
            resettingRef.current = false;
        }
    }, [previews]);

    const value = {
        appView,
        deliveryDestination,
        setDeliveryDestination,
        setAppView,
        loading,
        saveStatus:
            loading ||
            processingPhotos ||
            lastSave?.book !== book ||
            lastSave.photos.length !== photos.length ||
            lastSave.photos.some(
                (photo, index) => photo.id !== photos[index]?.id,
            )
                ? ("saving" as const)
                : lastSave.succeeded
                  ? ("saved" as const)
                  : null,
        photos,
        getPhoto,
        thumbnailUrls,
        photoUrls,
        retainPreviews,
        addPhotos,
        addEntePhotos,
        processingPhotos,
        processingProgress,
        skippedOnRestore,
        clearSkippedOnRestore,
        spreadPageNotice,
        clearSpreadPageNotice,
        blockedEntePhotos,
        waitForEnteOriginals,
        book,
        setBook,
        currentSpreadIndex,
        setCurrentSpreadIndex,
        addPage,
        removePage,
        reorderPages,
        updatePage,
        updateSlot,
        removeSlot,
        swapPhotos,
        movePhotoToPage,
        addPhotoToPage,
        setPageLayout,
        addTextBlock,
        updateTextBlock,
        removeTextBlock,
        undo,
        redo,
        canUndo,
        canRedo,
        startOver,
    };
    const [store] = useState(() => createBookStore(value));
    useLayoutEffect(() => store.update(value));

    if (restoreFailed) return <RestoreErrorDialog />;

    return (
        <BookContext.Provider value={store}>{children}</BookContext.Provider>
    );
}

function loadImage(src: string): Promise<HTMLImageElement> {
    return new Promise((resolve, reject) => {
        const img = new Image();
        img.onload = () => resolve(img);
        img.onerror = reject;
        img.src = src;
    });
}
