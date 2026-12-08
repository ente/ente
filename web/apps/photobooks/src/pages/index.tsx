import StartPage from "@/components/StartPage";
import styles from "@/components/landing/LandingPage.module.css";
import { useBook } from "@/context/book";
import { GlobalStyles } from "@mui/material";

export default function Home() {
    const { loading } = useBook("loading");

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
            {loading ? <div className={styles.landing} /> : <StartPage />}
        </>
    );
}
