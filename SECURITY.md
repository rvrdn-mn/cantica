# Security Policy

## Supported versions

Only the latest release gets security fixes. Please update before reporting.

| Version | Supported |
| --- | --- |
| 1.0.x (latest) | ✅ |
| Older | ❌ |

## Reporting a vulnerability

Please **don't open a public issue** for security problems. Report privately through
GitHub's [private vulnerability reporting](../../security/advisories/new).

Include the version, your macOS version, steps to reproduce and what an attacker could do.
You'll get a reply within 7 days. Please give us a reasonable time to fix it before sharing details.

## Download safety

- Only download Cantica from this repository's [Releases](../../releases), or build it yourself.
- Each release lists the DMG's SHA-256 checksum. Check it with `shasum -a 256 "Cantica.dmg"`.
- The app is not yet notarized by Apple, so macOS asks you to allow it once. A copy from anywhere
  else could be tampered with.

## How the app protects you

- No server, no accounts and no data sent to the developer. The code is open for anyone to check.
- Sign-in uses each service's own page. The app never sees your Spotify password, and Spotify uses
  PKCE so no secret is shipped in the app.
- Tokens and API keys are kept in the macOS Keychain, never in the preferences file.
- Spotify access is limited to your playlists; the app can't see or control your Spotify playback through it.
- The app is built with Apple's hardened runtime, so other code can't be injected into it to borrow its permissions.
- The YouTube player only takes messages from Cantica's own page.
- The troubleshooting log is off by default and readable only by your user.
- Every permission is optional and explained before it's asked.
