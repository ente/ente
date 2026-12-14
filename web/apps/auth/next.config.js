const fs = require("node:fs");
const path = require("node:path");
const simpleIcons = require("simple-icons");

// Ship one catalog so asset requests never disclose individual issuers.
const customDir = path.resolve(
    __dirname,
    "../../../mobile/apps/auth/assets/custom-icons",
);
const customIcons = require(`${customDir}/_data/custom-icons.json`).icons;
const icons = Object.values(simpleIcons).map(({ title, svg, hex }) => ({
    title,
    svg,
    hex,
}));
for (const { title, slug, hex, altNames } of customIcons) {
    const stem = slug ?? title.replaceAll(" ", "").toLowerCase();
    const svg = fs.readFileSync(
        path.join(customDir, "icons", `${stem}.svg`),
        "utf8",
    );
    icons.push({ title, svg, hex, altNames });
}
fs.writeFileSync(
    path.join(__dirname, "public/issuer-icons.json"),
    JSON.stringify(icons),
);

module.exports = require("ente-base/next.config.base.js");
