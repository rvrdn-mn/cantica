# App icon: Vinyl

A black record seen from above on album colours, with the notch as its label.

`app-icon-shader.html` draws it (and the other concepts) as a WebGL shader:
`draw(3)` renders the Vinyl icon at 2048 px. Downscale to 1024 px and add the
standard macOS drop shadow to get `Resources/AppIcon.png`; `scripts/build-app.sh`
turns that into `AppIcon.icns`.
