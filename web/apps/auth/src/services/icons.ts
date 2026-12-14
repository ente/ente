import type { Code } from "./code";

export interface IssuerIcon {
    svg: string;
    hex?: string;
}

interface CatalogEntry extends IssuerIcon {
    title: string;
    altNames?: string[];
}

const normalize = (name: string) => name.replaceAll(" ", "").toLowerCase();

export const loadIssuerIcons = async () => {
    const response = await fetch("/issuer-icons.json");
    if (!response.ok) throw new Error("Failed to load issuer icons");
    const entries = (await response.json()) as CatalogEntry[];
    const icons = new Map<string, IssuerIcon>();
    for (const icon of entries) {
        icons.set(normalize(icon.title), icon);
        for (const alias of icon.altNames ?? [])
            icons.set(normalize(alias), icon);
    }
    return icons;
};

export const issuerIcon = (icons: Map<string, IssuerIcon>, code: Code) => {
    const display = code.codeDisplay;
    const provider =
        display?.iconID && display.iconSrc !== ""
            ? display.iconID
            : code.issuer;
    let name = provider;
    try {
        name = decodeURIComponent(provider);
    } catch {
        // Issuer names can contain a literal percent sign.
    }
    const key = normalize(name.trim());
    return (
        icons.get(key) ??
        icons.get(key.split("(")[0]!) ??
        icons.get(key.split(".")[0]!)
    );
};
