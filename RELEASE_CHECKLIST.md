# Hide & Seek 2.0 · Build 12

Use this checklist before distributing the rebuild. The existing team, bundle ID, Game Center entitlement, privacy manifest and Xcode Cloud project identity are retained. Earlier provisioning and store checks should be verified for this version.

## Build and distribution

- [ ] Use stable Xcode 26 or later. Run the [automated checks](README.md#development), unsigned Release builds for simulator and device and the iPhone UI tests. Inspect the screenshots in the test results.
- [ ] Verify automatic signing for team `84URFQ3GPW` and App ID `hideandseek.themullers.org`. Check that the profile includes Game Center. Resolve any cached profile warnings in Xcode.
- [ ] Enable Game Center for this version in App Store Connect. Keep the multiplayer compatibility group separate from 1.x. Confirm the version and build number are available.
- [ ] Reconcile the privacy manifest, App Store privacy answers, permission prompts and policy. Cover precise locations, names, scoped IDs, gameplay, chat and reports. Review the encryption declaration for Apple's Keychain and CryptoKit APIs.
- [ ] Supply working HTTPS support and privacy URLs, a monitored safety contact, content rights, review notes, age rating, metadata and screenshots. Include practice instructions for App Review.
- [ ] Archive for a generic iOS device, validate, then distribute to internal TestFlight users for signed checks.

## On iPhones

Use at least three different Game Center accounts. Include a small iPhone, a restricted account and mixed Wi-Fi and cellular networks. Use a safe public play area and separate test accounts.

- [ ] Verify first-run practice, no camera or GPS prompts in practice, and no sign-in until hosting or joining. Verify upgrade from v1 preserves display name and sound settings.
- [ ] Check manual entry, pasted invites, QR scanning, camera denial, invalid codes and duplicate names. Open an invite on cold launch, with a join form open and with a saved room. Confirm that opening a link never starts matchmaking. Join at different times and verify a second room stays isolated. Test the eight-player limit.
- [ ] Verify role assignment, shuffle, timing presets and custom rules, readiness reset and location denial. Plan a zone before signing in and verify that Cancel discards it. Create a room with a plan, then verify it appears for a guest. Try Apple Maps search with location denied and while offline. Check satellite view, recentering, GPS accuracy and polygon undo and redo. Check approximate-only, inaccurate and out-of-zone fixes. Confirm that map setup alone never uploads a live player fix.
- [ ] Test head start, clue timing, trends, ally visibility, stale locations, boundary alerts, finding players, extending, expiry and rematch. Check tied ranks, individual finds, escapes, early departures and stopped rounds. Verify a found hider stops sharing and leaving the scoreboard preserves the scores on other phones.
- [ ] Toggle background sharing, deny or grant Always access, lock and unlock, and inspect the system location indicator. Pause location sharing and confirm the location indicator clears and teammates lose the pin. Resume and confirm background sharing stays off. Check that leaving, capture and round end stop GPS. Restoring an active session and extending a round after another phone’s local deadline must require explicit sharing consent on that phone.
- [ ] Exercise team chat, separate unsent drafts, editable quick replies, restricted chat, room chat, block and unblock, report review, removal and attempted rejoin. Confirm report excerpts stay hidden for restricted users.
- [ ] Interrupt one network, send messages and reconnect. Test one-way packet loss, withdrawal of readiness, intentional host departure and force-quit. Allow at least 15 seconds after detected host loss for takeover. Reopen the original host and verify convergence. Repeat with two players.
- [ ] Finish while one player is offline. Keep the room open until they rejoin and acknowledge the result. Test forgetting a saved room and restoring with the wrong Game Center account.
- [ ] Check light and dark appearance, VoiceOver, large Dynamic Type, Reduce Motion, keyboard dismissal, haptics, the keep-awake toggle and silent mode on the smallest supported screen.

Only share the room with trusted participants. Mobile connectivity and background execution are best effort. The game cannot be relied on for personal safety.
