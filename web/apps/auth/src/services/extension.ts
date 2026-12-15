import { isExtension } from "ente-base/app";
import { masterKeyFromSession } from "./account-keys";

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
        get: (id: number) => Promise<{ windowId: number }>;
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
    const { signInTabID } = await chrome.storage.session.get("signInTabID");
    if (typeof signInTabID === "number") {
        const tab = await chrome.tabs.get(signInTabID).catch(() => undefined);
        if (tab) {
            await chrome.windows.update(tab.windowId, { focused: true });
            return;
        }
    }

    const { id } = await chrome.tabs.create({
        url: chrome.runtime.getURL("index.html"),
        active: false,
    });
    if (id === undefined) return;
    await chrome.storage.session.set({ signInTabID: id });
    await chrome.windows.create({
        tabId: id,
        type: "popup",
        width: 440,
        height: 720,
    });
};

export const shareExtensionUnlock = async () => {
    const [{ signInTabID }, tab] = await Promise.all([
        chrome.storage.session.get("signInTabID"),
        chrome.tabs.getCurrent(),
    ]);
    if (tab?.id === undefined || signInTabID !== tab.id) return;
    const masterKey = await masterKeyFromSession();
    if (!masterKey) return;
    await chrome.storage.session.set({ masterKey });
    await chrome.storage.session.remove("signInTabID");
    await chrome.tabs.remove(tab.id);
};

export const extensionMasterKey = async () => {
    const { masterKey } = await chrome.storage.session.get("masterKey");
    return typeof masterKey === "string" ? masterKey : undefined;
};

export const clearExtensionUnlock = async () =>
    chrome.storage.session.remove("masterKey");

export const isExtensionLogoutPending = async () =>
    (await chrome.storage.local.get("logoutPending")).logoutPending === true;

export const setExtensionLogoutPending = (pending: boolean) =>
    pending
        ? chrome.storage.local.set({ logoutPending: true })
        : chrome.storage.local.remove("logoutPending");
