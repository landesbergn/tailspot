## What this is

The daily registry import found **{{LINES}} planes** that someone has caught where our plane type disagrees with the FAA file or tar1090-db. It could not tell which side is right, so it changed nothing for them: each plane keeps its type, and its catches keep their points, until a person answers.

There is no deadline. If you do nothing, nothing breaks. The lines stay open and so does this issue.

## What to do

### The short way

1. Open Claude Code in this repository and say: **"Answer the open registry review lines."**
2. Claude lists the lines, checks a second source for each one, and opens a pull request with the answers.
3. Claude asks you about two kinds of line only: an answer that moves a caught plane to another tier, and any military or notable airframe. Decide those.
4. Merge the pull request.
5. The next daily run (06:23 UTC) applies the answers and re-scores the catches. Close this issue.

### By hand

1. In one terminal, open a connection to the database and leave it running:
   `fly proxy 15432:5432 -a tailspot-db`
2. In a second terminal, from `backend/`, list the lines. This only reads:
   `DATABASE_URL=<the production URL, with host localhost:15432> npm run registry:import -- --plan-only --review-out review.json`
3. Open `review.json`. Each entry shows the plane's hex code (`icao24`), what we say (`ours`), what the source says (`theirs`), how many catches and devices it has, and a ready-made `decision` to fill in.
4. For each entry choose one answer:
   - `keep_ours`: our type is right. Nothing changes.
   - `take_theirs`: their type is right and always was. Past catches are re-scored.
   - `take_theirs_as_change`: the aircraft itself changed on a known date. Give that date as `changeDate`. Catches before it keep their score.
5. Copy each entry's `decision` into `backend/data/registry-review-decisions.json` under its hex code. Set `answer`, write a one-line `reason`, and put your name in `by`.
6. Open a pull request with that file and merge it.
7. The next daily run (06:23 UTC) applies the answers and re-scores the catches. Close this issue.

What evidence to look for, by kind of line: [backend/README.md, "Answering the review list"](https://github.com/landesbergn/tailspot/blob/main/backend/README.md#answering-the-review-list).

## Why the planes are not listed here

This repository is public, and the lines name planes and catches. A run with open lines opens this issue only when no issue with this title is open, so the number above is from the day it was opened.
