# Xeneon Edge EDID override

`xeneon-edid-2560x720.bin` is the Xeneon Edge's own base EDID block with three changes:

- standard timings removed (they listed 1920x1080, 1600x900 and 1280x720)
- CTA extension dropped (it lists TV modes, including 1080p)
- physical size set to the measured 35 x 10 cm (the original claims 34 x 20 cm)

Why: macOS picks 1920x1080 as the Xeneon's "Default" mode, and WindowServer maps
direct touch onto that default mode instead of the 2560x720 mode in use, so
touches past x=1920 are dropped. With only the 2560x720 timing left, that becomes
the default.

Apply with BetterDisplay Pro (Apple silicon): store it as the display's custom
EDID, then apply. `applyFactoryEDID` or unplugging restores the original.
