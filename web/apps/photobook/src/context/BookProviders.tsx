import PhotoImportControls from "@/components/PhotoImportControls";
import { BookProvider } from "@/context/BookContext";
import { CurrencyProvider } from "@/context/CurrencyContext";
import { PhotoImportProvider } from "@/hooks/usePhotoImport";
import type { ReactNode } from "react";

export default function BookProviders({ children }: { children: ReactNode }) {
    return (
        <CurrencyProvider>
            <BookProvider>
                <PhotoImportProvider>
                    {children}
                    <PhotoImportControls />
                </PhotoImportProvider>
            </BookProvider>
        </CurrencyProvider>
    );
}
