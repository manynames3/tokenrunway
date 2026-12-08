# TokenRunway for Apple Watch

The watch face shows whichever Claude or Codex limit runs out first, with that service's pet; the other service sits in a chip, and when one is out the countdown points you to the other. Swipe up for every limit. Complications and a Smart Stack widget show the same thing.

The Mac sends its readings to a small relay (`../relay/worker.js`, a Cloudflare Worker); the watch reads them from there. Only percentages, reset times and which service is busy leave the Mac.

## Install on your watch (free Apple ID)

1. `brew install xcodegen`, then `xcodegen` in this folder. Open `TokenRunway.xcodeproj`.
2. For both targets, Signing & Capabilities › Team: your Apple ID (Personal Team). If Xcode says the bundle id or app group is taken, change `dev.manynames3` to something of your own in `project.yml` and `Shared/Model.swift` and regenerate.
3. Pick your watch as the run destination (the iPhone it's paired with must be plugged in or on the same Wi-Fi, with Developer Mode on for both) and Run.
4. On the Mac: TokenRunway menu › Apple Watch & iPhone sync. Type the 8-digit code into the watch app.

A free Apple ID's install expires after 7 days; Run again from Xcode to renew it.
