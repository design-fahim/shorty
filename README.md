<p align="center"><img src="Assets/AppIcon.png" width="110" alt="Shorty icon"></p>

# Shorty 📸

**Lightshot-style screenshot app for Mac — mark it up, upload to your own Google Drive, share the link.**

[![Build DMG](https://github.com/design-fahim/shorty/actions/workflows/build-dmg.yml/badge.svg)](https://github.com/design-fahim/shorty/actions/workflows/build-dmg.yml)
[![Release](https://img.shields.io/github/v/release/design-fahim/shorty)](https://github.com/design-fahim/shorty/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

### ⬇️ [Download Shorty.dmg](https://github.com/design-fahim/shorty/releases/latest)

macOS 14+ · Apple Silicon & Intel · Website: https://design-fahim.github.io/shorty/

![Shorty preview](docs/preview.png)

- **⌘⇧9** → drag to select an area, annotate with pen / line / arrow / rectangle / marker / text
- ☁️ Cloud upload goes to **your own Google Drive** (no extra server, no extra account)
- 🔗 Anyone-with-the-link sharing, with **Copy / Open** buttons after upload

---

Lightshot-এর মতো Mac screenshot app — কিন্তু cloud মানে **তোমার নিজের Google Drive**।
আলাদা server নেই, আলাদা account নেই: Google account connect করলেই screenshot
Drive-এর **Shorty** folder-এ upload হয়, link anyone-with-the-link viewable হয়,
তারপর **Copy / Open** buttonসহ link আসে (link clipboard-এও copy থাকে)।

## কিভাবে কাজ করে

1. **⌘⇧9** চাপো (বা menu bar-এর camera icon → "Screenshot নাও")
2. Drag করে area select করো — বাইরের অংশ dim, size দেখায়, handle ধরে resize,
   ভেতরে drag করে move করা যায়
3. ডানদিকের toolbar: pen, line, arrow, rectangle, marker, text, color, undo
4. নিচের toolbar: **cloud upload** (বা Return), copy (⌘C), save PNG (⌘S), print, বাতিল (Esc)
5. Upload হলে link panel: **Copy link** / **Open** / Done

## Install

`Shorty.dmg` খুলে Shorty-কে Applications-এ drag করো। প্রথমবার খুলতে
**right-click → Open** লাগতে পারে (app এখনো notarized নয় — নিচে দেখো)।
প্রথম screenshot-এ macOS **Screen Recording** permission চাইবে:
System Settings → Privacy & Security → Screen Recording → Shorty allow,
তারপর app একবার বন্ধ করে আবার চালু করো।

দরকার: macOS 14 (Sonoma) বা তার পরে। Apple Silicon + Intel দুটোতেই চলে।

## একবারের setup: Google OAuth Client ID (৫ মিনিট)

Shorty-র নিজের server নেই, তাই Google-কে বলতে হয় এই app-টা কার।
এই Client ID-টাই সেই পরিচয় — password/secret কিছু নেই এতে।

1. [Google Cloud Console](https://console.cloud.google.com/) → নতুন project বানাও, নাম দাও **Shorty**
2. **APIs & Services → Library** → **Google Drive API** → Enable
3. **APIs & Services → OAuth consent screen** → External → app name **Shorty**,
   নিজের email দাও → Save। (Testing mode-এ থাকলে নিজের email-টা
   **Test users**-এ যোগ করো; Publish করলে যে কেউ connect করতে পারবে।)
4. **APIs & Services → Credentials → Create credentials → OAuth client ID**
   → Application type: **Desktop app** → নাম **Shorty** → Create
5. পাওয়া **Client ID** (`....apps.googleusercontent.com`) আর **Client Secret**
   (`GOCSPX-…`) copy করে Shorty → Settings-এ বসাও →
   **Save করে Google Drive connect করো** → browser খুলবে, নিজের Google
   account দিয়ে allow করলেই "connect হয়ে গেছে" page আসবে। শেষ।

> অন্যদের দিতে চাইলে Client ID + Secret `Info.plist`-এর `GoogleClientID` / `GoogleClientSecret`-এ বসিয়ে
> build করলেই user-দের শুধু Connect চাপতে হবে; প্রত্যেকের screenshot
> যাবে **তার নিজের** Drive-এ।

## Privacy

- Scope শুধু `drive.file`: Shorty কেবল **নিজের তৈরি করা** file-ই দেখতে পারে,
  তোমার Drive-এর বাকি কিছু না।
- Refresh token Mac-এর **Keychain**-এ থাকে, plain text-এ কোথাও না।
- Upload করা প্রতিটা screenshot-এর link **anyone with the link** viewable —
  link যার কাছে যাবে সে দেখতে পারবে। সংবেদনশীল কিছু হলে Drive থেকে
  sharing বন্ধ করে দিও।

## নিজে build করা

Mac-এ Xcode Command Line Tools থাকলেই হবে:

```bash
./build-dmg.sh   # → Shorty.dmg
```

GitHub-এ push করলেও `.github/workflows/build-dmg.yml` নিজে build করে
DMG artifact দেয় — Mac ছাড়াই DMG পাওয়ার পথ এটাই।

## জানা সীমা (v1)

- একবারে একটা display (mouse যেই screen-এ আছে সেটা)
- App ad-hoc signed, notarized নয় → প্রথমবার right-click → Open।
  সবার জন্য smooth install চাইলে Apple Developer ID ($99/বছর) দিয়ে
  sign + notarize করতে হবে।
- Lightshot-এর search-by-image / social share নেই — দরকার হলে পরে যোগ হবে।
