# Rebuild the Ente Auth Firefox extension

Use the source ZIP and unsigned Firefox ZIP from the same submission. The source ZIP
contains the web and Rust sources and their lockfiles. Its ZIP comment is
the full Git commit ID.

Use Ubuntu x86-64 with the same image as the **Build (Auth browser extension)**
run for that commit. See **Set up job** for the image and **Build and test
Auth extension** for the exact Node.js 24, npm, Rust and Cargo versions.
Use rustup, Info-ZIP 3.0, unzip and GNU coreutils. The npm lockfile pins
wasm-pack 0.15.1.

Use an empty build directory at the CI checkout path and the same Cargo
home. Set `SOURCE` to the absolute path of the source ZIP. For `COMMITTED_AT`,
use the commit's committer date, including its UTC offset. The build uses
the commit ID in the JavaScript bundle and the commit time for ZIP entries.

```sh
export TZ=UTC CI=true CARGO_HOME=/home/runner/.cargo
export GITHUB_SHA="$(unzip -z "$SOURCE" | tail -1)"
timestamp="$(date -u -d "$COMMITTED_AT" +%Y%m%d%H%M.%S)"
mkdir -p /home/runner/work/ente/ente
cd /home/runner/work/ente/ente
unzip -q "$SOURCE"
rustup target add wasm32-unknown-unknown
cd web
npm ci
npm run build:auth-extension
cd apps/auth/dist/extension-firefox
find . -type f -exec touch -t "$timestamp" {} +
find . -type f | LC_ALL=C sort | zip -Xq /tmp/ente-auth-firefox.zip -@
```

Compare the contents of `/tmp/ente-auth-firefox.zip` with the submitted
unsigned Firefox ZIP. Nightly builds use a different name and Firefox ID.
