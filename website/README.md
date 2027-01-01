# Titanhub download site

Source snapshot from `gh-pages` (ed8ce6b5), maintained here independently of
the application. Local preview: `python -m http.server 8080 --directory website`.
The site uses relative static assets, no third-party CDN scripts, and is
readable with JS disabled.

To deploy an approved revision, copy **contents of this directory** into the
root of the dedicated Pages publishing branch (including the assets folder).
Do not merge the gh-pages branch wholesale into master or upload executable
packages into Pages. Keep the latest-release link as the canonical source;
update versioned direct links only after verifying all asset names.
A mainland mirror should remain absent until verified against official
release artifacts. See [distribution guidance](../docs/download-distribution.md).
