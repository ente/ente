export type Currency = "USD" | "EUR";

export const currencySymbol: Record<Currency, string> = { USD: "$", EUR: "€" };

const europeanCountries = new Set([
    "AD",
    "AL",
    "AT",
    "AX",
    "BA",
    "BE",
    "BG",
    "BY",
    "CH",
    "CY",
    "CZ",
    "DE",
    "DK",
    "EE",
    "ES",
    "FI",
    "FO",
    "FR",
    "GB",
    "GG",
    "GI",
    "GR",
    "HR",
    "HU",
    "IE",
    "IM",
    "IS",
    "IT",
    "JE",
    "LI",
    "LT",
    "LU",
    "LV",
    "MC",
    "MD",
    "ME",
    "MK",
    "MT",
    "NL",
    "NO",
    "PL",
    "PT",
    "RO",
    "RS",
    "RU",
    "SE",
    "SI",
    "SJ",
    "SK",
    "SM",
    "UA",
    "VA",
    "XK",
]);

export async function fetchCurrency(): Promise<Currency> {
    const response = await fetch("/cdn-cgi/trace", { cache: "no-store" });
    if (!response.ok) throw new Error("Could not detect pricing currency.");
    const country = /^loc=([A-Z]{2})$/m.exec(await response.text())?.[1];
    return europeanCountries.has(country ?? "") ? "EUR" : "USD";
}
