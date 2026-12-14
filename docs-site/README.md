# docs-site

The bilingual (English / 简体中文) documentation site for TransFrame 2, built with
[VitePress](https://vitepress.dev) and published to GitHub Pages by `.github/workflows/docs.yml`.

## Commands

```sh
npm ci                # install the pinned toolchain (package-lock.json is committed)
npm run docs:dev      # sync assets + local preview with hot reload
npm run docs:build    # sync assets, check image references, build the static site
npm run docs:preview  # serve the built site in .vitepress/dist
```

## How the content is organized

```
index.md              English home (hero, features, showcase)
guide/                English guide pages
zh-CN/                简体中文 home, guide pages and changelog
public/assets/        generated — copied from ../Docs/assets by scripts/sync-assets.mjs
changelog.md          generated — copied from ../CHANGELOG.md by scripts/sync-assets.mjs
scripts/              asset sync + image reference check
.vitepress/config.mts site configuration (locales, nav, sidebar, local search, base /TransFrame2/)
```

`public/assets/` and `changelog.md` are generated on every `docs:dev` / `docs:build` run and are not committed, so the
site always renders what `Docs/assets/` and `CHANGELOG.md` currently contain. The Chinese changelog
(`zh-CN/changelog.md`) is translated by hand and must be updated together with `CHANGELOG.md`.

## Adding a page

1. Create the English page under `guide/` and the Chinese page under `zh-CN/guide/`.
2. Add both to the `sidebar` entries in `.vitepress/config.mts`.
3. Run `npm run docs:build` — VitePress fails the build on a dead internal link, and
   `scripts/check-assets.mjs` fails it on a missing image reference.
