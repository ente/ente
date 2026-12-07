import { fetchCurrency, type Currency } from "@/lib/pricing";
import log from "ente-base/log";
import { useEffect, useState, type ReactNode } from "react";
import { CurrencyContext } from "./currency";

export function CurrencyProvider({ children }: { children: ReactNode }) {
    const [currency, setCurrency] = useState<Currency>("USD");

    useEffect(() => {
        void fetchCurrency()
            .then(setCurrency)
            .catch((error: unknown) =>
                log.warn("Could not detect pricing currency", error),
            );
    }, []);

    return <CurrencyContext value={currency}>{children}</CurrencyContext>;
}
