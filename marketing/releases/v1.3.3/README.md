# v1.3.3

**Status:** header and search results images redrawn 2027-01-01; Noah picked "one big catch" from three drafts the same day. **Uploaded to App Store Connect 2027-01-01** (by Claude, through the API, at Noah's request) and placed on the 1.3.3 draft's U.S. English listing. 1.3.3 is not submitted, so they can still change. The live 1.3.2 listing keeps the v1.2.5 images.

## What changed from v1.2.5

Only the two creative images. The seven screenshots are unchanged (they stay in `../v1.2.6/`).

The v1.2.5 images fanned five catch cards. Each card's photo was the whole area inside the app's bracket, so every plane was a speck, and at search-result size the image read as blue rectangles. Search tap-through was about 5% (Aug 1–Nov 8).

| Image | Headline | Content |
|---|---|---|
| Search results (3:2) | What's that plane? Catch it. | One Legendary E-6 Mercury catch card, large, beside a three-line headline |
| Header (21:9) | Catch the planes overhead. | The same card beside the headline, inside the 16:9 centre crop iPhone shows |

- One card in place of five, so the card, the plane and the headline are each about twice as large.
- The photo is a tighter crop of the same real catch (`catch-photos/fw_e6_crowd.jpg`, crop 276x230+577+1430, enlarged to 1656 wide), so the plane is about three times bigger in the card. It is enlarged from a small area, so it is a little soft at full size.
- The bracket is drawn on top in the app's style, centred on the plane, as in v1.2.5. The card is the same simplified marketing redraw of the in-app catch card.
- The headlines are unchanged from v1.2.5.
- Not used: "spot it, catch it" (the live view with its label beside the card it becomes, a Southwest 737) and a three-card fan.

## Contents

- `creative/search_3x2_3840x2560.png`, `creative/header_21x9_3840x1646.png`: RGB, no alpha
- `source/creative.html`: the renderer for both (`#search`, `#header`)
- `source/ph/e6_tight.jpg`: the photo crop

## Upload

Done 2027-01-01 for en-US on version 1.3.3, with the asset library method in `../v1.2.5/README.md`. Two things differed from that note:

- Listing a localization's placements works now: `GET /v1/appStoreVersionLocalizations/{id}/placements`.
- An uploaded image can take more than 90 seconds to process. Wait until it has an `imageAsset` before deleting the old placement.

The six languages added to the 1.3.3 listing the same day (Spanish (Mexico), English (U.K.), English (Australia), German, Dutch, French) have no placements or screenshots of their own. Whether they fall back to the U.S. English images is not checked.

## Re-render

```bash
src="$PWD/marketing/releases/v1.3.3/source"; out=$(mktemp -d)
chrome="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
"$chrome" --headless=new --hide-scrollbars --force-device-scale-factor=2 --window-size=1920,1280 \
  --screenshot="$out/search.png" "file://$src/creative.html#search"
"$chrome" --headless=new --hide-scrollbars --force-device-scale-factor=2 --window-size=1920,823 \
  --screenshot="$out/header.png" "file://$src/creative.html#header"
echo "$out"   # then flatten: magick in.png -alpha off PNG24:out.png
```

Run it from the repo root, on a Mac (the type is SF Pro and SF Mono). A re-render on 2027-01-01 matched the uploaded files pixel for pixel.
