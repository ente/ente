import { useEffect } from "react";
import { isGalleryShortcutBlocked } from "../keyboard-shortcuts";
import { usePhotosNavigation } from "./PhotosNavigationContext";

export const gallerySettingsButtonID = "gallery-settings-button";

export const handleCleanupKeyDown = (
    event: KeyboardEvent,
    dismiss: () => void,
) => {
    if (event.key !== "Escape" || isGalleryShortcutBlocked(event)) return false;
    event.preventDefault();
    const focused = document.activeElement;
    dismiss();
    requestAnimationFrame(() => {
        if (focused && focused !== document.body && focused.isConnected) return;
        document.getElementById(gallerySettingsButtonID)?.focus();
    });
    return true;
};

export const listenForCleanupEscape = (
    target: EventTarget,
    dismiss: () => void,
) => {
    const handler = (event: Event) =>
        handleCleanupKeyDown(event as KeyboardEvent, dismiss);
    target.addEventListener("keydown", handler);
    return () => target.removeEventListener("keydown", handler);
};

export const useCleanupEscape = (enabled: boolean) => {
    const { dismissCleanupView } = usePhotosNavigation();
    useEffect(
        () =>
            enabled
                ? listenForCleanupEscape(document, dismissCleanupView)
                : undefined,
        [enabled, dismissCleanupView],
    );
};
