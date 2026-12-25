export const apps = {
    auth: { port: 3303, readyPath: "/login" },
    photos: { port: 3300, readyPath: "/signup" },
    memories: { port: 3310, readyPath: "/" },
    locker: { port: 3309, readyPath: "/signup" },
    share: { port: 3305, readyPath: "/" },
    space: { port: 3313, readyPath: "/signup" },
    photobook: { port: 3314, readyPath: "/" },
} as const;

export const appServersFor = (projects: readonly string[]) =>
    projects.includes("share") && !projects.includes("locker")
        ? [...projects, "locker"]
        : projects;
