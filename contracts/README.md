# API contracts

This directory holds the JSON the iOS app and the backend exchange. Both test
suites read the same files, so one side cannot change the wire format while its
own tests stay green.

It exists because that kept happening. Catch uploads 422'd on a nil pose, and
later on a missing callsign, for months. A challenge with no creator handle
dropped out of the list, and a catch with no rarity tier broke the catch log.
Each time, the app's tests and the server's tests both passed.

## What is here

- `requests/` holds request bodies written by the app's real request types and
  encoders. Where an endpoint has optional fields there is a `-minimal` file
  (every optional at its "nothing" value, as the app sends it for a plane with
  no callsign, no pose and no guess) and a `-full` file.
- `responses/` holds replies recorded from the real backend routes, including
  the cases with nulls: an unresolved airframe, a challenge whose creator has no
  handle, a catch-log entry with no tier, a champion with no handle.

## How each side uses it

The Swift test is `ios/Tailspot/TailspotTests/APIContractTests.swift`.

- It encodes each request again and compares it with the file in `requests/`.
  A difference or a missing file fails, and the failure prints the JSON to
  commit.
- It decodes every file in `responses/` with the decoder the app uses for that
  endpoint. The decode must not throw and must not lose rows.

The backend test is `backend/test/contracts.test.ts`.

- It sends every file in `requests/` to the real route, on the real app over
  the PGlite test database, and requires a 2xx.
- It replays a fixed scenario against the real routes and compares each reply
  with the file in `responses/`. Ids, tokens and invite codes are replaced with
  fixed values first. Keys are never removed, and a null stays a null.

Nothing is skipped quietly. A file that neither test knows about fails, and so
does a test entry with no file.

## Changing the wire format

Shipped apps keep sending the old requests and decoding the old replies for
months. A red contract test usually means "make the change additive", not
"re-record". Re-record only when the new shape is intended.

When the app sends something new:

1. Re-record the request files:
   `TEST_RUNNER_UPDATE_CONTRACTS=1 xcodebuild test -project ios/Tailspot/Tailspot.xcodeproj -scheme Tailspot -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' -only-testing:TailspotTests/APIContractTests`
2. Run `cd backend && npx vitest run test/contracts.test.ts`. It fails if the
   server rejects the new body.

When the server replies with something new:

1. Re-record the response files:
   `cd backend && UPDATE_CONTRACTS=1 npx vitest run test/contracts.test.ts`
2. Run the Swift suite `APIContractTests`. It fails if the app cannot decode
   the new reply.

Commit the changed files with the code change, and read the diff: it is the
change to the wire format.

## Adding an endpoint

Add the request to `requestBodies` or the reply's decoder to `responseDecoders`
in the Swift test, and the route to `REQUEST_ROUTES` or the scenario in the
backend test. Then record as above.

## Limits

- Both tests pin the same clock, 2026-09-15T12:00Z (`now` in the Swift test,
  `CONTRACT_NOW` in the backend test).
- Requests with no body (device registration, joining a challenge, leaving,
  cancelling, deleting a catch) have no request file. URL paths and query
  strings are not checked.
- The catch upload request is built from `UploadCatchRequest` directly, because
  `TailspotAccountClient.uploadCatch` needs a Keychain token that test hosts do
  not always have. The same applies to decoding the upload reply, the catches
  list and device registration: they use the app's types with a plain
  `JSONDecoder`, as the client does.
