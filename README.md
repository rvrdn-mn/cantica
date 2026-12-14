<p align="center"><img src="Resources/AppIcon.png" width="160" alt=""></p>

<h1 align="center">Cantica</h1>
<p align="center"><b>Your music, lyrics and controls in the MacBook notch.</b></p>

<p align="center">
  <a href="../../releases/latest"><img alt="Download DMG" src="https://img.shields.io/badge/Download-DMG-black?style=for-the-badge&logo=apple"></a>
  <img alt="macOS 14.2+" src="https://img.shields.io/badge/macOS-14.2%2B-black?style=for-the-badge">
  <img alt="Version" src="https://img.shields.io/badge/version-1.0-white?style=for-the-badge">
  <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-white?style=for-the-badge"></a>
</p>

<p align="center"><i>Play anything from the notch without ever leaving full screen.</i></p>

> **Note:** Cantica only uses each service in ways its rules allow: Apple's public
> search, YouTube's official API and player, and Spotify's own app and sign-in.
> See [How Cantica uses each service](#how-cantica-uses-each-service).

Cantica is a small menu-bar app for Macs with a notch. It shows what's
playing around the notch, lets you search and play songs from Apple Music,
Spotify and YouTube without leaving a full-screen app, and fills the lock
screen with the album cover and the lyrics drawn as constellations.

It runs quietly in the background, has no Dock icon, and is built to be light
on battery.

## Features

- **Notch island.** While music plays, a slim black pill hugs the notch with
  the cover and a live level meter. A new song briefly shows its title.
- **Player in the notch.** Click the notch or press **⌃⌥Space**: cover,
  scrubber, play controls, shuffle, repeat, ♡ and volume. It opens over
  full-screen apps and never brings Music or the browser to the front.
- **Search anywhere.** Press **⌥Space** to search Apple Music, Spotify and
  YouTube from the notch. An empty search shows each service's charts.
- **Saved.** Tap ♡ on any song, from YouTube, Apple Music or Spotify, and it
  goes into one Saved list in the notch. Tap a song there and it plays from
  where it came from, or press **Play all**. No account needed (see below).
- **One queue for every app.** Add songs from any service to Up Next and
  they play in order, handing over between Music, Spotify and YouTube.
- **Lyrics.** Synced lyrics in the player and one clean line under the notch.
  Songs in Hindi, Punjabi and other scripts are shown in English letters.
  **Meaning** translates a song's lyrics on your Mac.
- **Lock screen.** While music plays, the cover fills the whole lock screen
  under slowly moving water, and each sung line is drawn as a constellation.
  The same scene is available any time from Settings ▸ Full-screen lyrics.
- **Gestures.** Swipe sideways on the notch to skip, scroll on it for volume.
- **Quiet during calls.** When the microphone is in use, the notch extras
  hide and the music drops to a quarter.

## Install

Needs a Mac with macOS 14.2 or newer. A notch is recommended.

1. Download **Cantica.dmg** from [Releases](../../releases/latest) and open it.
2. Drag **Cantica** into **Applications**.
3. Open it from Applications.

Cantica isn't notarized by Apple yet, so the first time macOS says it
can't verify the app. To open it anyway:

1. Click **Done** on the warning.
2. Open **System Settings ▸ Privacy & Security**, scroll down, and click
   **Open Anyway** next to "Cantica was blocked".
3. Confirm with **Open Anyway** and your password.

You only need to do this once. Only download Cantica from this page.

### Check your download (recommended)

Each release lists the DMG's SHA-256 checksum and includes it as
`Cantica.dmg.sha256`. Before opening the DMG, check that yours matches. In
Terminal, in the folder you downloaded both files to:

```sh
shasum -a 256 -c Cantica.dmg.sha256    # must say: Cantica.dmg: OK
```

Then, after dragging Cantica into Applications, check that the app is intact
and still signed with the hardened runtime:

```sh
codesign --verify --deep --strict /Applications/Cantica.app && echo "signature OK"
codesign -dv /Applications/Cantica.app 2>&1 | grep -o 'flags=.*'    # must include "runtime"
```

If either check fails, don't open the app. Delete it and download it again from this page.

## First launch

A short setup window walks you through the permissions. Each one is
optional, and the app keeps working without it:

| Permission | Why |
| --- | --- |
| System audio recording | The glow and level meter move with the music. macOS only asks if you choose **Allow** under "Hear the music"; without it the glow breathes gently instead. Audio never leaves your Mac. |
| Control Music / Spotify | To read the song and playhead for lyrics, and to play from the notch. |
| Accessibility (optional) | So your keyboard's Next key follows the notch's queue. (Skips from AirPods and Control Center follow it without this.) |

Cantica opens at login by default. Turn that off in **Settings ▸ Open at login**.

## Accounts

- **Apple Music:** no sign-in. Search covers the whole catalogue. Songs in
  your library play right away; any other song opens in the Music app, to
  play or add there.
- **Spotify:** the notch always controls the Spotify app. Search lists songs
  in the notch and opens your pick in Spotify. To search Spotify itself, play
  songs directly and save to your Spotify playlists, connect once (below).
- **YouTube:** search lists songs in the notch. To play them in the notch,
  add your own free YouTube key once (below); without one, a pick opens on
  youtube.com in your browser.

### Spotify (about 2 minutes, once)

Spotify only lets registered apps sign you in, and a shared registration is
limited to 5 people, so each person makes their own free one:

1. Go to [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard),
   log in with your Spotify account and click **Create app**.
2. Give it any name and description. Under **Redirect URIs** add
   `cantica://spotify-callback`. Tick **Web API**, accept the terms and save.
3. Open the app's **Settings** and copy its **Client ID**.
4. In Cantica, choose **Connect Spotify** (Settings ▸ Accounts, or the menu),
   paste the Client ID, and sign in on Spotify's own page.

The app never sees your password; the sign-in token stays in your Keychain.

## YouTube

- **In the notch (with your key).** Search YouTube in the notch and pick a song. It plays in
  YouTube's own official player, with the video at the top of the notch.
  While the notch is closed, the video keeps playing in a small 200×200
  square beside the notch (YouTube doesn't allow hidden players); click ⌃ to
  open the notch or ✕ to stop. Prefer silence when it's closed? Settings ▸
  **YouTube when the notch closes ▸ Pause**. Videos whose owners don't allow
  embedding open on youtube.com instead.
- **In your browser.** Play YouTube in any browser (Safari, Chrome, Arc,
  Zen…), signed in with your own account, Premium included. The notch picks
  it up through macOS's Now Playing and its controls work, with nothing to
  turn on. Liking and saving to your YouTube playlists happen on YouTube.
- **Saved.** The ♡ in the notch keeps YouTube songs (and any other) in your
  Saved list, so you don't need a YouTube account for that either.

### YouTube key (free, about 3 minutes, once)

YouTube allows searching only through its official API, which needs a key.
A shared key would run out after about 100 searches a day for everyone, so
each person makes their own free one (about 100 searches a day each):

1. Go to [console.cloud.google.com](https://console.cloud.google.com), sign in
   and create a project (any name).
2. Open **APIs & Services ▸ Library**, find **YouTube Data API v3** and click
   **Enable**.
3. Open **APIs & Services ▸ Credentials ▸ Create credentials ▸ API key** and
   copy the key. (Optional: restrict it to the YouTube Data API v3.)
4. Paste it into Cantica: **Settings ▸ Accounts ▸ YouTube API key**.

The key stays in your Keychain. No card or payment is needed for this.

Other options in Settings:

- **Read YouTube tabs directly.** Reads the tab itself for a slightly more
  exact title and position. Your browser asks for permission (and Safari or
  Chrome need "Allow JavaScript from Apple Events" turned on).

## Your Saved list

Saved songs are kept only on your Mac, in
`~/Library/Application Support/Cantica/saved.json`, with each song's title,
artist, where it's from and its ID there. Nothing is uploaded, and it isn't
synced to your YouTube, Apple Music or Spotify accounts. On a Music song the
♡ also loves it in Music. Delete the file to clear the list.

## Privacy

- **No accounts, no analytics, no tracking, no ads.** The developer receives nothing.
- There is no Cantica server. The app talks only to the services you use: LRCLIB
  for lyrics, Apple for artwork and search, and Spotify or YouTube when you use them.
- Your Saved list stays in a file on your Mac. Sign-in tokens are kept in your
  Keychain. A troubleshooting log is kept only if you turn it on in Settings.

Full details: [Privacy Policy](PRIVACY.md).

## Battery

| What | How |
| --- | --- |
| Idle | When the music stops, drawing and listening stop completely. |
| Frame rate | 30 fps plugged in, 20 on battery, 12 in Low Power Mode. |
| Screen area | Only small click-through strips at the notch are drawn, never the whole screen. |
| Listening | The audio tap runs only while music plays, on efficiency cores. |
| Display asleep | Everything stops. |
| Lyrics and artwork | Fetched once per song and cached on disk. |

Typical use is about 3% CPU while playing and under 1% while paused.

## Build from source

Needs the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/rvrdn-mn/cantica.git
cd cantica
scripts/build-app.sh --open    # build/Cantica.app
scripts/make-dmg.sh            # build/Cantica.dmg
```

`scripts/test.sh` runs the logic checks (it also runs before every build).
For the in-app end-to-end checks, turn on the developer tools with
`defaults write com.rvrdn.cantica developerTools -bool YES`, then use
**Run self-test** in Settings. It takes over Music and plays songs.

`open "build/Cantica.app" --args --demo` runs the app against made-up
songs, with no player needed. Handy for screenshots.

## Notes

- **Lock screen:** macOS has no public way for apps to draw on the lock
  screen. Like other notch utilities, Cantica uses a private window
  server call for it, looked up at runtime. If a future macOS removes it,
  Settings says "Not supported" and the rest of the app keeps working.
- **Lyrics** come from [LRCLIB](https://lrclib.net), a free, open lyrics
  database. Songs without synced lyrics show no lyrics strip.

## How Cantica uses each service

Cantica sticks to each service's public, documented ways in:

| Service | What Cantica uses | What it doesn't do |
| --- | --- | --- |
| Apple Music | The Music app (AppleScript), Apple's public iTunes Search API and its public charts feed | No Apple Music web sign-in and no private Apple APIs |
| YouTube | The official YouTube Data API with your own key, and YouTube's official embedded player, always on screen and at least 200×200 | No scraping of YouTube pages, no private YouTube APIs, no hidden or audio-only playback. The video pauses when the Mac locks or the full-screen lyrics cover it |
| Spotify | The Spotify app (AppleScript and spotify: links), and the Spotify Web API only with your own Client ID | No shared Client ID and no reading of Spotify web pages |
| Lyrics | LRCLIB, fetched when a song plays and cached only on your Mac | No lyrics are stored in this repository |

If you change Cantica, please keep it this way. Each service's terms apply
to anyone who uses it, and rights holders can raise a concern through an
[issue](../../issues).

## Contributing

Bug reports, ideas and pull requests are welcome. Open an [issue](../../issues)
first for anything big. Run `scripts/test.sh` before sending a change, and keep
the app light on battery and out of the way. Please follow the
[Code of Conduct](CODE_OF_CONDUCT.md). Security problems go through the
[Security Policy](SECURITY.md), not public issues.

## License

Cantica is free software under the [GNU General Public License v3.0](LICENSE).
You may use, study, share and change it. If you share a changed version, it
must stay under the same license, with its source code available.

## Disclaimer

Cantica is an independent project. It is not affiliated with, endorsed by or
sponsored by Apple, Spotify, Google/YouTube or LRCLIB. Apple Music, Spotify and
YouTube are trademarks of their owners. Lyrics, artwork and music belong to their
rights holders. Cantica shows them for personal listening and keeps only a local
cache. Use of each service is subject to that service's own terms.
Rights holders with a concern can open an [issue](../../issues) and it will be
handled promptly.
