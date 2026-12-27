# App Store Privacy Labels — Tailspot

This document records the App Store "App Privacy" nutrition-label answers for Tailspot, with a justification for each answer for future App Review reference. It follows the app's privacy manifest, `ios/Tailspot/Tailspot/PrivacyInfo.xcprivacy`. The manifest and the label in App Store Connect are separate surfaces: the manifest does not fill in the label, so a change to one needs the same change to the other, and to this file.

**Last reviewed:** 2026-12-26
**For version:** 1.3.2 and forward

> REVIEW: App Store privacy labels are self-reported. Apple's guidelines state that you must accurately reflect all data your app collects, including data collected by third-party SDKs. Have a lawyer or your technical lead confirm these answers before submitting to App Store Review, particularly after any SDK additions.

---

## Data used to track you

**Answer: No** — Tailspot does not track users across apps or websites owned by other companies, and does not use data for targeted advertising. The manifest sets `NSPrivacyTracking` to false and lists no tracking domains.

*Justification:* No advertising SDKs and no IDFA. The one analytics SDK, PostHog, is used for Tailspot's own product analytics; its data is not linked with third-party data for advertising and is not shared with a data broker.

> REVIEW: Confirm with Apple's guidelines and/or a lawyer that PostHog product analytics keyed to the anonymous device ID stays outside the "tracking" definition under ATT (App Tracking Transparency), which covers linking data with third-party data for advertising or sharing it with a data broker.

---

## Data linked to you

Every type below is declared **Linked = Yes**. Apple's "linked to the user's identity" includes pseudonymous identifiers, and everything Tailspot collects is keyed to the anonymous device ID. There is no name, email or account, but that does not make the data "not linked" in Apple's sense.

### Location — Precise location

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** App functionality

*Justification:* GPS and compass heading are matched against live aircraft positions to identify planes. The GPS coordinates at the moment of each catch are uploaded with the catch, keyed to the device ID, for catch validation. While the app is open it also sends a bounding box around the user to fetch nearby aircraft. Location is not used for advertising and is not shown publicly.

**App Review note:** iOS Location permission is `NSLocationWhenInUseUsageDescription` (when-in-use only). The app does not request always-on location. Background location is not used.

---

### Identifiers — Device ID

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** Analytics, App functionality

*Justification:* An anonymous ID minted by the Tailspot server on first launch and kept in the Keychain. It is the backend device ID (catches, leaderboard, challenges) and the PostHog distinct ID. It is not tied to an Apple ID, email or advertising identifier. The APNs push token, sent only when the user allows notifications, is stored on the same device row and falls under this type.

---

### Identifiers — User ID

**Collected:** Yes (when the user chooses a handle)
**Linked to identity:** Yes
**Purpose:** App functionality

*Justification:* The handle is a self-chosen nickname, entirely optional. It is shown publicly on the leaderboard and to other participants in a challenge. It is tied to the device ID; there is no real name, email or account.

---

### User Content — Other user content

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** App functionality

*Justification:* Catch records (aircraft, time, the direction the phone was pointing at the press, the bonus-round answer) and what Challenges sends: the challenge name a user types, who joined, and placements and points.

---

### Usage Data — Product interaction

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** Analytics

*Justification:* PostHog product events and session replay (screenshots of the app's screens, with catch photos masked and the live camera view excluded), keyed to the device ID.

---

### Diagnostics — Crash data

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** Analytics, App functionality

*Justification:* Crash summaries from Apple's on-device MetricKit are sent to PostHog, keyed to the device ID.

---

### Diagnostics — Performance data

**Collected:** Yes
**Linked to identity:** Yes
**Purpose:** Analytics, App functionality

*Justification:* Hang rate, launch time and peak memory from MetricKit are sent to PostHog, keyed to the device ID.

---

## Data NOT collected (explicit negatives for App Review clarity)

The following data types are NOT collected and should be marked as "Not Collected" in the App Store privacy label:

| Data type | Not collected because… |
|---|---|
| **Health & fitness** | App has no health or fitness features. |
| **Financial info** | No payments, purchases, or financial data of any kind. |
| **Contacts** | No access to Contacts. |
| **Emails or text messages** | The app can open a pre-filled Mail or Messages draft (feedback, challenge invites); the user sends it from their own account and the app does not read or store it. |
| **Photos or videos** | Catch photos are stored on the device only and are never uploaded, so they are not "collected" in Apple's sense. Session replay masks them, and the live camera view never reaches replay. |
| **Audio data** | No microphone use. |
| **Browsing history** | No in-app browser. |
| **Search history** | Hangar search runs on the device; the search text is not sent anywhere. |
| **Sensitive info** | None. |

---

## Notes on App Review submission process

1. The privacy label is set in App Store Connect under your app → App Privacy. It is separate from the privacy policy URL field.
2. The privacy policy URL (required for any app with a 4+ rating that collects user data) points to the hosted version of `privacy-policy.md`, https://tailspot.app/privacy.html. This URL must be live before submitting for review.
3. If App Review questions any data type, the justifications in this document are the first thing to reference.
