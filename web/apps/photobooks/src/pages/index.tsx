import StartPage from "@/components/StartPage";
import styles from "@/components/landing/LandingPage.module.css";
import { useBook } from "@/context/book";
import { GlobalStyles } from "@mui/material";
import { useRouter } from "next/router";
import { useEffect } from "react";

export default function Home() {
    const router = useRouter();
    const { book, loading } = useBook("book", "loading");
    const hasBook = book.pages.length > 0;

    useEffect(() => {
        if (!loading && hasBook) void router.replace("/app");
    }, [loading, hasBook, router]);

    return (
        <>
            <GlobalStyles
                styles={{
                    "html, html body": {
                        backgroundColor: "#f6f4ee",
                        colorScheme: "light",
                    },
                    "@media (min-width: 901px) and (prefers-reduced-motion: reduce)":
                        { "html, html body": { backgroundColor: "#17b02f" } },
                }}
            />
            {loading || hasBook ? (
                <div className={styles.landing} />
            ) : (
                <StartPage />
            )}
        </>
    );
}
