import { isExtension } from "ente-base/app";
import { clearSessionStorage } from "ente-base/session-storage";
import { savedAuthToken } from "ente-base/token";
import { getAuthenticatorEntityKey } from "./remote";

interface ExtensionStorage {
    get: (key: string) => Promise<Record<string, unknown>>;
    set: (items: Record<string, unknown>) => Promise<void>;
    remove: (key: string) => Promise<void>;
}

declare const chrome: {
    runtime: { getURL: (path: string) => string };
    storage: { local: ExtensionStorage; session: ExtensionStorage };
    tabs: {
        create: (options: {
            url: string;
            active: boolean;
        }) => Promise<{ id?: number }>;
        get: (
            id: number,
        ) => Promise<{ windowId: number; url?: string; pendingUrl?: string }>;
        update: (id: number, options: { active: true }) => Promise<unknown>;
        getCurrent: () => Promise<{ id?: number } | undefined>;
        remove: (id: number) => Promise<void>;
    };
    windows: {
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
            return;
        }
    }

    const { id } = await chrome.tabs.create({
        url: chrome.runtime.getURL("index.html"),
        active: false,
    });
    if (id === undefined) throw new Error("Missing extension sign-in tab");
    try {
        await chrome.storage.session.set({ signInTabID: id });
        await chrome.windows.create({
            tabId: id,
            type: "popup",
            width: 440,
            height: 720,
        });
    } catch (e) {
        await Promise.allSettled([
            chrome.storage.session.remove("signInTabID"),
            chrome.tabs.remove(id),
        ]);
        throw e;
    }
};

export const shareExtensionUnlock = async (authenticatorKey: string | null) => {
    const [{ signInTabID }, tab] = await Promise.all([
        chrome.storage.session.get("signInTabID"),
        chrome.tabs.getCurrent(),
    ]);
    if (tab?.id === undefined || signInTabID !== tab.id) {
        clearSessionStorage();
        throw new Error("Unexpected extension sign-in tab");
    }
    await chrome.storage.session.set({ authenticatorKey });
    clearSessionStorage();
    await chrome.storage.session.remove("signInTabID");
    await chrome.tabs.remove(tab.id);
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
