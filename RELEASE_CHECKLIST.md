# Hide & Seek 1.0 release checklist

The source tree is configured as an iPhone-only iOS 26 app with Game Center,
background location, camera-based QR scanning, and a privacy manifest. Complete
the account-owned steps below before uploading the first public build.

## Required before Archive / Upload

- [x] Open the intended non-beta Xcode once and accept Apple's Xcode license.
  Command-line builds from the installed stable Xcode currently stop at the
  unaccepted license; accepting legal terms must be done by the account owner.
- [ ] In Certificates, Identifiers & Profiles, confirm App ID
  `org.themullers.madeleine.seek` exists for team `84URFQ3GPW` and enable Game
  Center. Regenerate/download the automatic provisioning profile afterward.
- [ ] In App Store Connect, create version 1.0, enable Game Center for that app
  version, and save the multiplayer compatibility settings.
- [ ] Remove or replace the two malformed cached provisioning profiles if Xcode
  continues warning that a profile has no UUID. Let automatic signing generate
  a clean profile with the Game Center entitlement.
- [ ] Supply real HTTPS Privacy Policy and Support URLs in App Store Connect.
  Do not use placeholders. The Support destination must publish a monitored
  contact method for safety/chat reports.
- [ ] Confirm the app name, subtitle, description, keywords, age rating, content
  rights, screenshots, and review contact. The app contains private-room chat,
  precise location sharing, and user safety controls; answer the age-rating and
  user-generated-content questions accordingly.

## App privacy answers to verify

The bundled privacy manifest declares these data types as linked to the user,
used only for app functionality, and not used for tracking:

- precise location;
- user ID (the app UUID / Game Center-scoped identity used for reconnection);
- name;
- other user content (chat and in-room safety reports);
- gameplay content.

There is no advertising, cross-app tracking, or custom analytics in this tree.
App Store Connect's privacy answers must match the shipping build and any
external policy page exactly.

## Physical-device release gate

Use sandbox/TestFlight Game Center accounts on at least three real iPhones and
run all of these before public release:

- [ ] Host on cellular and join from a different Wi-Fi network several miles
  away; verify the exact six-character code connects only that room.
- [ ] Start with two players, background both apps, lock both screens, switch
  Wi-Fi/cellular, then foreground and verify map/chat/game time converge.
- [ ] Force-quit the host during a two-player round. Allow at least 15 seconds
  for the survivor takeover, then reopen the old host and verify both converge
  on the higher-epoch host.
- [ ] Repeat with three players while a non-host disconnects during election;
  verify exactly one host and delivery of chat queued during the interruption.
- [ ] End a round while one client is offline. Verify the host waits, the client
  reconnects to the finished result, acknowledges it, and both can then leave.
- [ ] Verify When In Use and Always location flows, background location
  indicator, denied/restricted permission UI, camera denial/manual code entry,
  Game Center sign-in and parental multiplayer/chat restrictions.
- [ ] Exercise report-and-block, host safety-report review, persistent room ban,
  Dynamic Type, VoiceOver, dark mode, and a small supported iPhone.

## Archive

After the checks above, select a generic iOS device with the stable Xcode,
choose **Product > Archive**, validate the archive, and resolve every signing or
App Store Connect warning before distribution. A no-signing Release build is a
compile/configuration check; it does not replace an authenticated archive or
physical Game Center validation.

## Operational note

Game Center carries gameplay over the internet and the app automatically
retries, queues bounded reliable commands, migrates authority, and retains
last-known state. No mobile app can communicate during a total loss of both
Wi-Fi and cellular service. The UI deliberately keeps the game/map/chat visible
with last-known labels and resumes synchronization when connectivity returns;
it must not be represented as an emergency or personal-safety service.
