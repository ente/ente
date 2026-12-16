import { isExtension } from "ente-base/app";
import log from "ente-base/log";
import { clearSessionStorage } from "ente-base/session-storage";
import { savedAuthToken } from "ente-base/token";
import { getAuthenticatorEntityKey } from "./remote";

interface ExtensionStorage {
    get: (key: string | string[]) => Promise<Record<string, unknown>>;
    set: (items: Record<string, unknown>) => Promise<void>;
    remove: (key: string | string[]) => Promise<void>;
}

declare const chrome: {
    action: { openPopup?: (options: { windowId: number }) => Promise<void> };
    runtime: { getURL: (path: string) => string };
    storage: { local: ExtensionStorage; session: ExtensionStorage };
    tabs: {
        create: (options: {
            url: string;
            active: boolean;
        }) => Promise<{ id?: number; windowId: number }>;
        get: (
            id: number,
        ) => Promise<{ windowId: number; url?: string; pendingUrl?: string }>;
        update: (id: number, options: { active: true }) => Promise<unknown>;
        getCurrent: () => Promise<{ id?: number } | undefined>;
        remove: (id: number) => Promise<void>;
    };
    windows: {
        get: (id: number) => Promise<{ focused: boolean }>;
        getCurrent: () => Promise<{ id: number; focused: boolean }>;
        update: (id: number, options: { focused: true }) => Promise<unknown>;
        create: (options: {
            tabId: number;
            type: "popup";
            width: number;
            height: number;
        }) => Promise<unknown>;
    };
};

export const isExtensionPopup = () =>
    isExtension &&
    new URLSearchParams(window.location.search).get("popup") === "1";

export const openExtensionSignIn = () =>
    navigator.locks.request("extension-sign-in", focusOrOpenSignIn);

const signInKeys = ["signInTabID", "originWindowID"];

const focusOrOpenSignIn = async () => {
    if (typeof (await extensionSession()) !== "string") {
        window.location.reload();
        return;
    }
    const { signInTabID } = await chrome.storage.session.get("signInTabID");
    if (typeof signInTabID === "number") {
        const tab = await chrome.tabs.get(signInTabID).catch(() => undefined);
        if (
            tab &&
            (tab.pendingUrl ?? tab.url)?.startsWith(chrome.runtime.getURL(""))
        ) {
            await chrome.tabs.update(signInTabID, { active: true });
            await chrome.windows.update(tab.windowId, { focused: true });
            window.close();
            return;
        }
    }

    const { id, windowId } = await chrome.tabs.create({
        url: chrome.runtime.getURL("index.html"),
        active: false,
    });
    if (id === undefined) throw new Error("Missing extension sign-in tab");
    try {
        await chrome.storage.session.set({
            signInTabID: id,
            originWindowID: windowId,
        });
        await chrome.windows.create({
            tabId: id,
            type: "popup",
            width: 440,
            height: 720,
        });
        window.close();
    } catch (e) {
        await Promise.allSettled([
            chrome.storage.session.remove(signInKeys),
            chrome.tabs.remove(id),
        ]);
        throw e;
    }
};

export const saveExtensionUnlock = (authenticatorKey: string | null) =>
    chrome.storage.session.set({ authenticatorKey });

export const finishExtensionSignIn = async (
    authenticatorKey: string | null,
) => {
    const [{ signInTabID, originWindowID }, tab] = await Promise.all([
        chrome.storage.session.get(signInKeys),
        chrome.tabs.getCurrent(),
    ]);
    if (tab?.id === undefined || signInTabID !== tab.id) {
        clearSessionStorage();
        throw new Error("Unexpected extension sign-in tab");
    }
    await saveExtensionUnlock(authenticatorKey);
    clearSessionStorage();
    try {
        await chrome.storage.session.remove(signInKeys);
        if (!chrome.action.openPopup || typeof originWindowID !== "number")
            return;
        const signInWindow = await chrome.windows.getCurrent();
        if (!signInWindow.focused) return;
        await chrome.windows.update(originWindowID, { focused: true });
        try {
            await chrome.action.openPopup({ windowId: originWindowID });
        } catch {
            if ((await chrome.windows.get(originWindowID)).focused)
                await chrome.windows.update(signInWindow.id, { focused: true });
            return;
        }
        await chrome.tabs.remove(tab.id);
    } catch (e) {
        log.warn("Could not return to the Auth popup", e);
    }
};

export const extensionSession = async () => {
    if (!(await savedAuthToken())) return "login";
    const { authenticatorKey } =
        await chrome.storage.session.get("authenticatorKey");
    if (typeof authenticatorKey === "string") return { authenticatorKey };
    // The first code may have been added on mobile since sign-in.
    if (authenticatorKey === null && !(await getAuthenticatorEntityKey()))
        return { authenticatorKey: null };
    return "unlock";
};

export const clearExtensionUnlock = async () =>
    chrome.storage.session.remove("authenticatorKey");

export const isExtensionLogoutPending = async () =>
    (await chrome.storage.local.get("logoutPending")).logoutPending === true;

export const setExtensionLogoutPending = (pending: boolean) =>
    pending
        ? chrome.storage.local.set({ logoutPending: true })
        : chrome.storage.local.remove("logoutPending");
