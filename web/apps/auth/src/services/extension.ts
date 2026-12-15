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
        update: (id: number, options: { active: boolean }) => Promise<unknown>;
        getCurrent: () => Promise<{ id?: number } | undefined>;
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
    await chrome.storage.session.set({ signInTabID: id });
    if (id !== undefined) await chrome.tabs.update(id, { active: true });
};

export const shareExtensionUnlock = async () => {
    const [{ signInTabID }, tab] = await Promise.all([
        chrome.storage.session.get("signInTabID"),
        chrome.tabs.getCurrent(),
    ]);
    if (signInTabID === undefined || signInTabID !== tab?.id) return;
    const masterKey = await masterKeyFromSession();
    if (!masterKey) return;
    await chrome.storage.session.set({ masterKey });
    await chrome.storage.session.remove("signInTabID");
};

export const extensionMasterKey = async () => {
    const { masterKey } = await chrome.storage.session.get("masterKey");
    return typeof masterKey === "string" ? masterKey : undefined;
};

export const clearExtensionUnlock = async () =>
    chrome.storage.session.remove("masterKey");
