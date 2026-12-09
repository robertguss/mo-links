# iPhone 1-Tap Share Sheet Shortcut

Save any link from Safari, X, Reddit, YouTube, or any iOS app straight into your `mo-links` **Unsorted** inbox in under 50 ms.

## Prerequisites

- Your `mo-links` URL (for example, `https://mo-links.exe.xyz`).
- Your `MO_LINKS_API_TOKEN` value (stored in `fnox` / server env; never committed to git).

## 3-Step Shortcut Setup (Apple Shortcuts app)

1. **Create Shortcut & Enable Share Sheet:**
   - Open **Shortcuts** on iPhone → tap **+** → name it **Save to mo-links**.
   - Tap the info icon (**i**) → enable **Show in Share Sheet**.
   - Tap the top **Receive** bar → select **URLs** (and optionally **Safari web pages**).
2. **Add `Get Contents of URL`:**
   - **URL:** `https://YOUR_HOST/api/save`
   - **Method:** `POST`
   - **Headers:**
     - `Authorization`: `Bearer YOUR_MO_LINKS_API_TOKEN`
     - `Content-Type`: `application/json`
   - **Request Body:** `JSON`
     - Key `url` (Text) → **Shortcut Input**
3. **Add `Show Notification`:**
   - Body: `Saved to mo-links` (or inspect `Get Dictionary Value` for `duplicate` / `link.title` to distinguish new vs. already saved).

## Quick Verification

Share any HTTPS link from Safari to **Save to mo-links**:
- First tap returns HTTP `201` with `{"created": true, "duplicate": false, "link": {...}}`.
- Sharing the same link again (even with `utm_*` tracking params) returns HTTP `200` with `{"created": false, "duplicate": true, "link": {...}}`.
