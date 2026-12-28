# The documentation site

For maintainers. [site/README.md](../site/README.md) says how to work on it.

## On Vercel

Import the repository, and set in the project:

| Setting | Value |
|---|---|
| Root Directory | `site` |
| Include files outside the root directory | On. The build reads the READMEs and builds a demo |
| Node.js version | 24 |
| Environment variables | None. The option to expose system variables stays on |

`site/vercel.json` has the rest. Each push to `main` that changes something the site shows
deploys it. `site/scripts/changed.sh` decides this.

The domain is `headwater.kyawzayartun.com`. To use another, add it to the project, and create
the CNAME record that Vercel shows. The site reads its address from `VERCEL_PROJECT_PRODUCTION_URL`, so deploy
once more after the domain works. Then the canonical links and the sitemap use it.

## The demo

Vercel has no Flutter, so `site/scripts/demo.sh` clones the version that is written there.
Raise it when an example needs a newer one. The CI job "Documentation site" has no
Flutter either, so it fails first if this stops working.

If this gets too slow or breaks, build the site in GitHub Actions and upload it with
`vercel deploy --prebuilt`. That needs a Vercel token as a secret of the repository.

## When a package is released

The package pages come from the READMEs on `main`, not from pub.dev. If `main` describes
something that is not published yet, the site shows it too early. Release soon after.

A new package needs a line in `site/scripts/sources.mjs`.
