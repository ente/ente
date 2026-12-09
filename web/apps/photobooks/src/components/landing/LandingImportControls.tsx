import { ArrowRightIcon } from "@/components/icons";
import { useBook } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import Link from "next/link";
import { useId } from "react";

export default function LandingImportControls() {
    const inputId = useId();
    const errorId = useId();
    const { book, loading } = useBook("book", "loading");
    const {
        fileInputRef,
        enteUrl,
        setEnteUrl,
        enteError,
        importError,
        importing,
        handleImportEnte,
    } = usePhotoImport();
    const busy = loading || importing;
    const error = enteError?.message ?? importError;

    return (
        <>
            <form
                className="album"
                onSubmit={(event) => {
                    event.preventDefault();
                    if (!busy && enteUrl.trim()) void handleImportEnte();
                }}
            >
                <input
                    id={inputId}
                    placeholder="Paste an Ente album link"
                    aria-label="Ente album link"
                    aria-invalid={Boolean(enteError)}
                    aria-describedby={error ? errorId : undefined}
                    inputMode="url"
                    autoComplete="off"
                    spellCheck={false}
                    disabled={busy}
                    value={enteUrl}
                    onChange={(event) => setEnteUrl(event.target.value)}
                />
                <button
                    className="btn green-bg"
                    type="submit"
                    disabled={busy || !enteUrl.trim()}
                >
                    Start
                </button>
            </form>
            <button
                className="linkbtn"
                type="button"
                disabled={busy}
                onClick={() => fileInputRef.current?.click()}
            >
                or upload photos from your device
            </button>
            {!loading && book.pages.length > 0 && (
                <Link className="btn continue-book" href="/app">
                    Continue existing photobook
                    <ArrowRightIcon fontSize="small" />
                </Link>
            )}
            {error && (
                <p
                    id={errorId}
                    role="alert"
                    style={{
                        background: "#fff",
                        color: "#a11c1c",
                        borderRadius: 8,
                        padding: "12px 16px",
                        textAlign: "left",
                    }}
                >
                    {error}
                </p>
            )}
        </>
    );
}
