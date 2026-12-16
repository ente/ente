const headers = {
    "Access-Control-Allow-Origin": "*",
    "Cache-Control": "private, no-store",
};

export default {
    async fetch(request: Request) {
        if (request.method === "OPTIONS")
            return new Response(null, {
                status: 200,
                headers: {
                    ...headers,
                    "Access-Control-Allow-Methods": "GET, OPTIONS",
                    "Access-Control-Allow-Headers":
                        "X-Auth-Access-Token, X-Client-Package, X-Client-Version",
                    "Access-Control-Max-Age": "86400",
                },
            });
        if (request.method !== "GET")
            return new Response(null, { status: 405, headers });

        const { pathname, searchParams } = new URL(request.url);
        if (pathname !== "/preview/" && pathname !== "/download/")
            return new Response(null, { status: 404, headers });
        const fileID = searchParams.get("fileID");
        if (!fileID || !/^\d+$/.test(fileID))
            return new Response(null, { status: 400, headers });
        const token = request.headers.get("X-Auth-Access-Token");
        if (!token) return new Response(null, { status: 401, headers });

        const kind = pathname === "/preview/" ? "thumbnail" : "download";
        const museum = await fetch(
            `https://api.ente.com/photobook/files/${kind}/v3/${fileID}`,
            {
                headers: {
                    "X-Auth-Access-Token": token,
                    "X-Forwarded-For":
                        request.headers.get("CF-Connecting-IP") ?? "",
                    "X-Client-Package":
                        request.headers.get("X-Client-Package") ?? "",
                },
                redirect: "manual",
            },
        );
        if (!museum.ok)
            return new Response(null, { status: museum.status, headers });

        const { url } = await museum.json<{ url: string }>();
        const file = await fetch(url);
        if (!file.ok)
            return new Response(null, { status: file.status, headers });
        return new Response(file.body, {
            headers: {
                ...headers,
                "Content-Type": "application/octet-stream",
                "Content-Disposition": "attachment",
                "X-Content-Type-Options": "nosniff",
                "Content-Security-Policy": "sandbox allow-downloads",
                "X-Frame-Options": "DENY",
                "Referrer-Policy": "no-referrer",
            },
        });
    },
} satisfies ExportedHandler;
