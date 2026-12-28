# The documentation site

Built with [Starlight](https://starlight.astro.build). It needs Node.js 22.23 or later.

```bash
npm install
npm run dev
```

| Path | Holds |
|---|---|
| `src/content/docs` | The guides |
| `snippets` | The Dart code that the guides show. It is analyzed and tested with the other packages |
| `scripts/sync.mjs` | Copies the READMEs, `COMPATIBILITY.md` and the protocol into the site. Change the originals, not the copies |
| `scripts/links.mjs` | Finds links in the built site that lead nowhere |
| `scripts/demo.sh` | Builds `examples/market` for the demo page |

`npm run dev` and `npm run build` copy the pages first. The demo needs Flutter and
takes a minute, so build it once with `npm run demo`.

To show code in a guide, put it between `// #region name` and `// #endregion` in a
file in `snippets`, and use `<Snippet file="reading.dart" region="name" />`.
