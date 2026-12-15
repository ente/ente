import { isExtension } from "ente-base/app";
import { masterKeyFromSession } from "./account-keys";

declare const chrome: {
    runtime: { getURL: (path: string) => string };
    storage: {
        session: {
            get: (key: string) => Promise<Record<string, unknown>>;
            set: (items: Record<string, unknown>) => Promise<void>;
            remove: (key: string) => Promise<void>;
        };
    };
    tabs: {
        create: (options: {
            url: string;
            active: boolean;
        }) => Promise<{ id?: number }>;
        getCurrent: () => Promise<{ id?: number } | undefined>;
        remove: (id: number) => Promise<void>;
    };
    windows: {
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

export const openExtensionSignIn = async () => {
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
