# TestFleet website

This folder is a standalone One project. Use One 3.32.0, run `one dev` here for local development and open this folder as the project root to use the One MCP server. The checked-in PNGs mirror the two Mac demo screenshots in the repository’s docs folder. Refresh them together.

Run `one check && one test && one verify && one export`. Compare `public/install.sh` against `dist/static/install.sh` with `cmp` before publishing. Wrangler serves only `dist/static`. From this directory deploy the existing custom domain using `wrangler deploy -c wrangler.jsonc` and verify the root page, both screenshots, GitHub URL and installer after deployment. Keep the installer revision and digest pinned until a new public release is tested.
