import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import {
    activeSectionID,
    initialNavigationState,
    navigationReducer,
} from "../src/components/gallery/navigation/navigation-state";
import {
    gallerySettingsButtonID,
    handleCleanupKeyDown,
    listenForCleanupEscape,
} from "../src/components/gallery/navigation/use-cleanup-escape";

interface FakeElement {
    getClientRects: () => { length: number };
    closest: (selector: string) => unknown;
}

const body = { isConnected: true };
const settingsButton = { focus: vi.fn() };
let overlays: FakeElement[] = [];
let activeElement: { isConnected: boolean } | null = null;
let frames: (() => void)[] = [];

beforeEach(() => {
    overlays = [];
    activeElement = body;
    frames = [];
    settingsButton.focus.mockClear();
    vi.stubGlobal("document", {
        querySelectorAll: () => overlays,
        get activeElement() {
            return activeElement;
        },
        body,
        getElementById: (id: string) =>
            id === gallerySettingsButtonID ? settingsButton : null,
    });
    vi.stubGlobal("getComputedStyle", () => ({ visibility: "visible" }));
    vi.stubGlobal("requestAnimationFrame", (callback: () => void) => {
        frames.push(callback);
        return frames.length;
    });
});
afterEach(() => {
    vi.unstubAllGlobals();
});

const runFrames = () => frames.splice(0).forEach((callback) => callback());

const keyDown = (
    key: string,
    target?: { closest: (selector: string) => unknown },
) => {
    const event = {
        key,
        target: target ?? { closest: () => null },
        defaultPrevented: false,
        preventDefault: vi.fn(() => {
            event.defaultPrevented = true;
        }),
    };
    return event;
};

const press = (key: string, dismiss: () => void) =>
    handleCleanupKeyDown(keyDown(key) as unknown as KeyboardEvent, dismiss);

const visibleDialog = (): FakeElement => ({
    getClientRects: () => ({ length: 1 }),
    closest: () => null,
});

describe("Escape on a cleanup screen", () => {
    test("dismisses the screen", () => {
        const dismiss = vi.fn();
        const event = keyDown("Escape");
        expect(
            handleCleanupKeyDown(event as unknown as KeyboardEvent, dismiss),
        ).toBe(true);
        expect(dismiss).toHaveBeenCalledOnce();
        expect(event.preventDefault).toHaveBeenCalledOnce();
    });

    test("ignores other keys", () => {
        const dismiss = vi.fn();
        expect(press("Enter", dismiss)).toBe(false);
        expect(dismiss).not.toHaveBeenCalled();
    });

    test("leaves Escape to an open dialog, menu or file viewer", () => {
        overlays = [visibleDialog()];
        const dismiss = vi.fn();
        press("Escape", dismiss);
        expect(dismiss).not.toHaveBeenCalled();
    });

    test("still dismisses when the only dialogs are hidden", () => {
        overlays = [
            { getClientRects: () => ({ length: 0 }), closest: () => null },
            {
                getClientRects: () => ({ length: 1 }),
                closest: (selector) =>
                    selector === '[aria-hidden="true"]' ? {} : null,
            },
        ];
        const dismiss = vi.fn();
        press("Escape", dismiss);
        expect(dismiss).toHaveBeenCalledOnce();
    });

    test("does not steal Escape from a text field", () => {
        const dismiss = vi.fn();
        handleCleanupKeyDown(
            keyDown("Escape", {
                closest: () => ({}),
            }) as unknown as KeyboardEvent,
            dismiss,
        );
        expect(dismiss).not.toHaveBeenCalled();
    });

    test("dismisses the screen when a checkbox is focused", () => {
        const dismiss = vi.fn();
        const checkbox = {
            closest: (selector: string) =>
                selector.split(", ").includes("input") ? {} : null,
        };
        handleCleanupKeyDown(
            keyDown("Escape", checkbox) as unknown as KeyboardEvent,
            dismiss,
        );
        expect(dismiss).toHaveBeenCalledOnce();
    });

    test("does nothing if another handler already consumed the key", () => {
        const dismiss = vi.fn();
        const event = keyDown("Escape");
        event.defaultPrevented = true;
        handleCleanupKeyDown(event as unknown as KeyboardEvent, dismiss);
        expect(dismiss).not.toHaveBeenCalled();
    });
});

describe("focus after dismissing", () => {
    test("moves to Settings when the focused element was removed", () => {
        const focused = { isConnected: true };
        activeElement = focused;
        press("Escape", () => (focused.isConnected = false));
        expect(settingsButton.focus).not.toHaveBeenCalled();
        runFrames();
        expect(settingsButton.focus).toHaveBeenCalledOnce();
    });

    test("moves to Settings when nothing was focused", () => {
        press("Escape", vi.fn());
        runFrames();
        expect(settingsButton.focus).toHaveBeenCalledOnce();
    });

    test("stays put when focus was outside the screen", () => {
        activeElement = { isConnected: true };
        press("Escape", vi.fn());
        runFrames();
        expect(settingsButton.focus).not.toHaveBeenCalled();
    });
});

describe("listenForCleanupEscape", () => {
    const escape = () => Object.assign(new Event("keydown"), { key: "Escape" });

    test("dismisses on Escape until it is stopped", () => {
        const target = new EventTarget();
        const dismiss = vi.fn();
        const stop = listenForCleanupEscape(target, dismiss);
        target.dispatchEvent(escape());
        expect(dismiss).toHaveBeenCalledOnce();
        stop();
        target.dispatchEvent(escape());
        expect(dismiss).toHaveBeenCalledOnce();
    });
});

test("dismissing duplicates returns to where the user was", () => {
    let state = navigationReducer(initialNavigationState, {
        type: "showAlbumOverview",
        albumFilter: "shared",
    });
    const origin = state.destination;
    state = navigationReducer(state, {
        type: "showCleanup",
        section: "duplicates",
    });
    expect(activeSectionID(state)).toBe("duplicates");
    state = navigationReducer(state, { type: "dismissCleanup" });
    expect(state.overlay).toBeUndefined();
    expect(state.destination).toBe(origin);
    expect(activeSectionID(state)).toBe("albums");
});

test("dismissCleanup never closes search", () => {
    const searching = navigationReducer(initialNavigationState, {
        type: "enterSearchMode",
    });
    expect(navigationReducer(searching, { type: "dismissCleanup" })).toBe(
        searching,
    );
});
