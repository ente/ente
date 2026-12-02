export const isGalleryShortcutBlocked = (event: KeyboardEvent) => {
    if (event.defaultPrevented) return true;
    const target = event.target;
    if (
        target &&
        "closest" in target &&
        (target as Element).closest(
            'input:not([type="checkbox"]), textarea, [contenteditable="true"]',
        )
    )
        return true;
    return Array.from(
        document.querySelectorAll<HTMLElement>(
            '[role="dialog"], [role="alertdialog"], [role="menu"]',
        ),
    ).some(
        (element) =>
            element.getClientRects().length > 0 &&
            !element.closest('[aria-hidden="true"]') &&
            getComputedStyle(element).visibility !== "hidden",
    );
};
