# Hide & Seek

An iPhone game for two to eight friends in the same neighborhood. One person sets a play zone, assigns teams and gives the hiders a head start. Seekers follow timed distance clues and confirm each find in person.

## Try it on one phone

Open `HideAndSeek.xcodeproj` in Xcode 26 or later. Select **HideAndSeek** and an iPhone running iOS 26 or later. A simulator works for practice.

Choose **Try a practice round** → **Ready up** → **Start round**. After ten seconds, tap a hider and confirm the catch. Find both within a minute to win. A rematch swaps roles. Practice runs locally with three simulated players and needs neither Game Center nor location permission. Apple Maps may need a connection to load map tiles.

## Play with friends

Use the same version on all devices. Each player needs a separate Game Center account. Signed builds need the Game Center capability and a configured App ID. Version 2 uses a new protocol and recovery format. Finish any version 1 game before updating. Player names and the sound preference carry over.

1. Pick a safe public place and agree where to regroup. Choose **Host a game**. Share the code or QR invite only with friends.
2. Choose a circular zone or draw a polygon. Set the search time, head start and clue interval. Tap a role to change it or shuffle the teams.
3. Each player joins, checks the roster and zone, then taps **Ready up** inside the zone. Changes to teams, rules and the boundary require fresh check-in.
4. The host starts the round. Seekers wait out the head start. Both teams see teammates on the map and receive approximate ranges to opponents. The host can extend the search or end it early.
5. Use room chat to regroup. A player can block messages or send an in-room report to the host. The host can remove players. Leave the room to stop sharing and remove the local recovery copy.

## Privacy and failure behavior

- The code selects a Game Center matchmaking group. Treat it as an invitation anyone can forward. The app derives a room identity from the local account, a device Keychain secret and the room code. Rejoining needs the same iPhone and account.
- The host processes precise positions during play and relays chat. Hosts can change, so only play with people you trust. Team chat and the map are filtered for each participant. A modified host can access the data it processes. Reports are handled inside the room.
- The protected recovery file contains the play zone, identities, game state, recent messages, local blocks and any host reports. Live GPS fixes and ranges stay in memory. Recovery expires six hours after the last lobby save or thirty minutes after a round ends. Expired copies are cleared when checked.
- Background sharing is opt-in for each round. iOS can suspend the app, and players may temporarily see stale information. Automatic handoff, queued commands and retries are best effort. If two groups play separately during a network split, one host’s state wins when they reconnect. Private history held only by a lost host can be lost. This game cannot provide emergency tracking.

## Development

The app compiles `HideAndSeek/Core` directly. Swift Package Manager builds that same source as `SeekCore` for testing on macOS and Linux. No third-party packages or application server are required.

| Location | Responsibility |
| --- | --- |
| `Core/Room.swift` | Admission, team rules, deadlines, moderation and scores |
| `Core/Geometry.swift`, `Radar.swift` | Zone validation, GPS freshness and player-specific clues |
| `Core/Relay.swift`, `Storage.swift` | Replication, retries, election, snapshots and packet encoding |
| `Core/Practice.swift` | Local simulation using the live rules |
| `Platform/` | Session lifecycle, GameKit, Core Location, recovery and sound |
| `UI/` | SwiftUI screens, maps, QR invites and camera |

With Swift 6.2 or later, run the rules and replication suite followed by the session scenario. The scenario substitutes in-memory transport, GPS, storage and audio for Apple services.

```sh
swift test --parallel -Xswiftc -warnings-as-errors
Tests/Integration/run.sh
```

In Xcode, use **Product → Test** with an iPhone simulator for the practice UI flow. The shared scheme and [CI workflow](.github/workflows/ios.yml) include the UI test. See [the release checklist](RELEASE_CHECKLIST.md) for checks that need signed devices.
