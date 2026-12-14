# Privacy Policy

_Last updated: 14 December 2026_

Cantica is an open-source Mac app that runs entirely on your computer. **The developer does not collect,
receive, store, sell or share any of your data.** There are no accounts, no analytics, no crash
reporting, no ads and no server run by us.

## What stays on your Mac

| Data | Where | Why |
| --- | --- | --- |
| Settings | macOS preferences (`com.rvrdn.cantica`) | Remember your choices |
| Lyrics, artwork and chart lists | `~/Library/Caches/Cantica` | Avoid fetching the same thing twice |
| Spotify sign-in token, your YouTube API key (if added) | macOS Keychain | Stay connected; search YouTube with your key |
| Saved list (title, artist, source, song ID) | `~/Library/Application Support/Cantica/saved.json` | Your ♡ songs. Delete the file to clear it |
| Troubleshooting log (song titles, errors), **off by default** | `~/Library/Logs/Cantica.log`, readable only by you, capped at 1 MB | Only if you turn on **Settings ▸ Keep a troubleshooting log**, to attach to a bug report. Never uploaded; turning it off deletes it |
| Share cards you choose to save | `~/Pictures` | Only when you press Share |
| Self-test results (song titles, screenshots of the notch), **only if you run it** | `~/Library/Logs/Cantica Self-Test` and `~/Library/Logs/Cantica.log` | Only when you run the developer self-test or stress test. Never uploaded; delete the folder and log to clear them |

System audio is analysed live, in memory, to drive the visuals, and only after you choose **Allow**
under "Hear the music". It is never recorded, saved or sent.
To show what's playing, the app reads macOS's Now Playing (the song any app or browser tab is playing)
on your Mac. That reading never leaves your Mac.
The app checks whether the microphone is in use (to quiet music during calls) but never listens to it.
Lyrics are translated on your Mac with Apple's Translation, with no network.

## What leaves your Mac, and to whom

To show lyrics, artwork and search results, the app contacts these services directly. Each one sees
your IP address and the request itself (usually a song title and artist), under its own privacy policy.

| Service | When | What it receives |
| --- | --- | --- |
| [LRCLIB](https://lrclib.net) | Lyrics for each song | Title, artist, album, duration |
| Apple (iTunes Search, charts feed) | Artwork, search, charts | Search text, song IDs, your country |
| Spotify | Only after you connect Spotify | Search text and playback commands, with your Spotify token |
| YouTube / Google | Only when you search or play YouTube | Search text and video IDs, plus your own API key if you added one |

Nothing is sent to the developer, and nothing is shared between these services by us.

## Your control

- Every permission is optional and can be removed in **System Settings ▸ Privacy & Security**.
- Disconnect Spotify in **Settings ▸ Accounts**.
- To remove everything, quit the app, delete it from Applications, and delete
  `~/Library/Preferences/com.rvrdn.cantica.plist`, `~/Library/Caches/Cantica`,
  `~/Library/Application Support/Cantica`, `~/Library/WebKit/com.rvrdn.cantica`, `~/Library/Logs/Cantica.log`
  and `~/Library/Logs/Cantica Self-Test`. Spotify's
  token is removed when you disconnect in Settings; a YouTube key is removed when you clear its field.

## Children

Cantica is not aimed at children and collects no data from anyone.

## Changes

If this policy changes, the new version will be posted here with a new date.
Because Cantica is open source, you can check all of this in the code.

## Contact

Questions? Open an [issue](../../issues).
