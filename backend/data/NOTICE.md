# Data notices

## notable-airframes.json

Derived from **plane-alert-db**, a community-maintained list of notable
aircraft: https://github.com/sdr-enthusiasts/plane-alert-db

Copyright (C) 2022-2024 by SDR-Enthusiasts, Ramon F. Kolb (kx1t), and contributors

plane-alert-db is made available under the Open Database License (ODbL) 1.0:
https://opendatacommons.org/licenses/odbl/1-0/

`notable-airframes.json` is a filtered and re-mapped extract of that database
(see `src/notable/mapping.ts` for the rules, `npm run notable:snapshot` to
regenerate it). As a derivative database it is offered under the same licence,
ODbL 1.0. The server reads only this committed file; it never fetches the
upstream list.

`generatedAt` in the file is the date it was last regenerated from upstream
(`npm run notable:refresh`, or `notable:snapshot`). One exception: the
snapshot dated 2026-11-21 had the rows covered by `src/notable/reviewed.ts`
patched in place on 2026-12-11 and 2026-12-12, without pulling in the rest of
upstream's changes since.
