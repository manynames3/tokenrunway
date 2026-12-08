# ADR-016: The Apple Watch app reads the Mac's readings from a hosted relay

- **Status**: Accepted
- **Date**: 2026-12-08
- **Related**: [design/02-features.md](../design/02-features.md#apple-watch), `native/src/relay.rs`, `relay/worker.js`, `watch/`

## Context

The watch needs the limits all day, away from the desk and the home network, and its complications refresh in the background. The readings live in the app on the Mac. The project has no paid Apple Developer account yet, so iCloud (CloudKit) isn't available to sign with.

## Decision

The Mac pushes a small snapshot (per service: whether a turn is open, and each limit's percent, reset time and window length) to a Cloudflare Worker with KV, only while **Apple Watch sync** is switched on. The Mac holds a random 256-bit token in `~/.claude-usage-monitor/watch-sync.json` (mode 600); the watch gets it once by typing an 8-digit code the Mac registers for 10 minutes. KV keys are a SHA-256 of the token, snapshots expire after 7 days without an update, and bodies are capped at 16 KB. The Mac sends a change at most every 2 minutes and a heartbeat every 15, under KV's free 1,000 writes a day. The watch app (SwiftUI, watchOS 10) and its complications fetch it and keep the last one in an App Group.

## Alternatives considered

- **iCloud (CloudKit)**: no server to run, but needs the paid developer account; the planned replacement once it's active.
- **Through the iPhone (WatchConnectivity)**: needs an iPhone app as well and the phone nearby.
- **The wall display's local server**: only reachable at home, and only while the watch is on the same Wi-Fi.

## Consequences

- The readings (no account, email or token) leave the Mac and sit on Cloudflare, readable by anyone with the token.
- The relay runs on the maintainer's Cloudflare account; others building the app point `RELAY` and `relayURL` at their own Worker.
- When the Mac sleeps, the watch keeps the last reading and says when the Mac was last seen.
