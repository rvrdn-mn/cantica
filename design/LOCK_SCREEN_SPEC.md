# Lock screen + stars (approved design)
Reference: open lock-scene-prototype.html in a browser; port its WebGL fragment shader (FS) to Metal and its 2D drawing to Core Animation/Core Graphics.

5. LYRICS IN LATIN SCRIPT ONLY
   - From LRCLIB, prefer a result whose synced lyrics are mostly Latin script (check all /api/search candidates for the same track and duration).
   - If only non-Latin lyrics exist (e.g. Devanagari), transliterate each line: `s.applyingTransform(.toLatin, reverse: false)` then `.stripDiacritics` (or CFStringTransform with kCFStringTransformToLatin + kCFStringTransformStripCombiningMarks). Never display Devanagari. Apply to the cache too (bump the cache key).

6. WHERE THE STARS APPEAR
   - The under-notch lyrics are plain: one clean line, current word slightly brighter, no stars.
   - Constellations only on the lock screen, and in an optional "Full-screen lyrics" mode from the menu or panel (Esc closes it).
7. LOCK SCREEN = THE ALBUM COVER, FULL SCREEN
   - Remove the small card/rectangle and the small "now playing" chip. While music plays and the screen is locked, the song's cover fills the whole screen (aspect-fill, slight blur of ~1 px, soft highlight roll-off, gentle vignette, a soft darker band where the stars sit), with slow liquid drift and ripples spreading from each star as its word lands. Cross-fade (0.8 s) when the song changes. Your own wallpaper returns when music stops.
   - Constellation exactly as in the prototype: random-walk layout scored for spread and at most one crossing; dashed faint sketch first; bright line drawn in with a comet head; lines stop 11 px short of stars; stars with magnitude, glow and fine diffraction spikes; tiny unnamed field stars; small lowercase labels; big 72 pt semibold word placed above/below its star to avoid lines, letters arriving one by one (35 ms stagger, blur to sharp, rise of 18 px); a ring pulse when a word lands; the finished line lingers as a faint ghost drifting up, and stars break into dust as a line leaves.
   - Implementation: a Metal fragment shader compiled at runtime with device.makeLibrary(source:) (no Xcode needed) for the cover/ripples, and Core Animation / Core Graphics for the stars and text. Cap at 30 fps and pause when nothing is playing. Report the CPU you measure.
