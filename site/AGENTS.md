# site/ — the handbook

- Docsify site, deployed by `.github/workflows/pages.yml` on push. `_sidebar.md` is the navigation; a new page needs a link there and in the relevant page's prose.
- The guest reads this handbook: `tool/build_agent_docs.sh` concatenates `site/` into `assets/agent_docs.md`, `buildHarness` copies it to `workspace/.pocket/docs.md`, and `pocket-docs.ts` exposes `read_docs`. After editing `site/`, run the script and commit the bundle.
- Write for the person using the app: what it does, what it cannot do yet, and the exact steps. Keep examples in the app's language — 12-hour times, no commit hashes, no internal file names unless the user needs them.
- Keep one page per feature and let the sidebar carry the order; do not let a page grow a second copy of another page's facts.
- If behavior changes, the page changes in the same commit. A stale handbook is worse than a missing one, because the agent quotes it.
