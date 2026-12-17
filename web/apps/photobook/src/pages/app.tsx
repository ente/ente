import { useBook } from "@/context/book";
import { usePhotoImport } from "@/hooks/usePhotoImport";
import { Box, CircularProgress } from "@mui/material";
import dynamic from "next/dynamic";
import { useRouter } from "next/router";
import { useEffect } from "react";

const ImportProgress = dynamic(() => import("@/components/ImportProgress"), {
    ssr: false,
});

const AppShell = dynamic(() => import("@/components/AppShell"), {
    ssr: false,
    loading: AppLoading,
});

function AppLoading() {
    const { importActive } = usePhotoImport();
    if (importActive) return <ImportProgress />;
    return (
        <Box
            sx={{
                minHeight: "100vh",
                display: "flex",
                alignItems: "center",
                justifyContent: "center",
            }}
        >
            <CircularProgress sx={{ color: "#08C225" }} />
        </Box>
    );
}

export default function Home() {
    const router = useRouter();
    const { book, loading } = useBook("book", "loading");
    const { importActive } = usePhotoImport();
    const emptyBook = !loading && !importActive && book.pages.length === 0;

    useEffect(() => {
        if (emptyBook) void router.replace("/");
    }, [emptyBook, router]);

    if (loading) return importActive ? <ImportProgress /> : null;
    return emptyBook ? null : <AppShell />;
}
