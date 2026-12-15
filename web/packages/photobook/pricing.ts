import { currencyForCountry } from "ente-photobook-layout-wasm";

export type Currency = "USD" | "EUR";

export const currencySymbol: Record<Currency, string> = { USD: "$", EUR: "€" };

export async function fetchCurrency(origin = ""): Promise<Currency> {
    const response = await fetch(`${origin}/cdn-cgi/trace`, {
        cache: "no-store",
    });
    if (!response.ok) throw new Error("Could not detect pricing currency.");
    const country = /^loc=([A-Z]{2})$/m.exec(await response.text())?.[1];
    return currencyForCountry(country ?? "") as Currency;
}
