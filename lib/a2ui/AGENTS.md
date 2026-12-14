# lib/a2ui — the Home surface

- `pocket_catalog.dart` is the only catalog. The agent composes from it; the app never hand-builds a card that the catalog could have supplied. A new visual idea is a new component here, with `Pd` tokens and 12-hour times.
- `home_controller.dart` reads `workspace/.pocket/home.json`, bounds it (256 KB, 100 messages) and pins `surfaceId: home` and the catalog id, because the guest writes the file but the app owns what can render.
- The change signal is a 32-bit FNV hash of the bytes, not size + mtime: the guest can rewrite the board inside one mtime tick.
- `dismissAnsweredQuestion(sourceComponentId)` walks from the tapped component up to its `QuestionCard` and drops the card with every reference, so an answered question leaves at once. The file is untouched, so the next board replaces what remains.
- `home_preview.dart` renders an always-painted copy behind the tab stack and captures `workspace/.pocket/home.png`; `preview_home` requests come through `preview-request.json` and are answered with meta beside the PNG.
- `pocket-home.ts`, `pocket-day.ts`, `pocket-preview.ts` and `pocket-docs.ts` are always written by `PiContextWriter`, and `render_home`/`read_day`/`preview_home`/`read_docs` are always in Pi's allowlist.

Tests: `test/home_controller_test.dart`, `test/home_preview_test.dart`, `test/app_test.dart`.
