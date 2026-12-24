import styles from "@/components/landing/LandingPage.module.css";
import { useBook } from "@/context/book";
import dynamic from "next/dynamic";

const StartPage = dynamic(() => import("@/components/StartPage"), {
    ssr: false,
});

export default function Home() {
    const { loading } = useBook("loading");

    return loading ? <div className={styles.landing} /> : <StartPage />;
}
