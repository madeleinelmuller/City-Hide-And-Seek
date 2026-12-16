# Hide & Seek

[![iOS](https://github.com/madeleinelmuller/City-Hide-And-Seek/actions/workflows/ios.yml/badge.svg?branch=main)](https://github.com/madeleinelmuller/City-Hide-And-Seek/actions/workflows/ios.yml)

Play outdoor hide and seek with two to eight friends on iPhone. Draw a play zone, split into teams and give hiders a head start. Timed clues tell you when an opponent is getting closer. Seekers confirm each find in person. You can also play a full practice round with three simulated players.

## Play solo

Open `HideAndSeek.xcodeproj` in Xcode 26 or later. Select **HideAndSeek** and an iPhone or simulator running iOS 26 or later.

1. Choose **Play solo practice**, pick your role, then tap **Ready up** → **Start round**.
2. **As a seeker**, wait for the countdown. Follow the changing ranges and tap the map or step 10 m at a time with the arrows. When a clue reads 20 m or less, tap that hider and confirm the catch. Find both before time runs out.
3. **As a hider**, move during the head start. Dodge the simulated seeker, who can catch you within 10 m. Keep at least one hider free until time runs out.
4. Check the search recap and standings. **Swap teams & play again** keeps the score for the next round.

Until your first move, practice runs as a guided demo. In that mode you can rehearse a catch at any distance. Simulation runs on the phone without signing into Game Center or granting location access. Apple Maps may need a connection to load map tiles.

## Play with friends

Use the same build on every phone. Each player needs a separate Game Center account. Signed builds need the Game Center capability and a configured App ID. Version 2 uses a new protocol and recovery format. Finish any version 1 game before updating. The player name and sound preference carry over.

1. Agree on a safe public area and a meeting point. Choose **Host a game**. To set a boundary before signing in, tap **Plan a play zone**, choose a location, then tap **Use this zone**. You can edit or remove this draft before creating the room. Canceling discards it. Share the resulting invite with trusted friends. Guests can type the code, paste the invitation or scan its QR code. Opening a `cityhideandseek://join/ABC234` link fills in the review screen. Check the code before tapping **Join room**.
2. In the lobby, confirm or edit the play zone. Search for a place or pan the map, then set a circular boundary or draw a polygon. Assign roles or shuffle teams. Choose a preset or adjust the timings.
3. Check the roster and boundary. Everyone must tap **Ready up** inside the zone. Changing the setup resets readiness. The host starts the round.
4. Wait out the head start if you’re seeking. Both teams can see teammates on the map and get approximate distances to opponents. Only mark a hider found when you’ve spotted them in person. No physical contact is needed.
5. Use room chat to regroup or team chat to coordinate during play. Quick replies are editable drafts. Tap **Send** to share. The host can adjust clue timing, add five minutes or end a round early.
6. After a completed round, each remaining player on the winning team earns a win. Individual finds and escapes are tracked separately. Equal win counts share a rank. Stopped and incomplete rounds award nothing. Scores follow a player through reconnection and team swaps. Leaving gives up the seat for the next round.

| Preset | Head start | Search | Clue interval |
| --- | ---: | ---: | ---: |
| Sprint | 10 s | 1 min | 5 s |
| Classic | 1 min | 10 min | 15 s |
| Expedition | 3 min | 30 min | 45 s |

## Privacy, control and recovery

- **Location** — The host processes precise positions during play. Active teammates see each other on the map. Opponents see rounded ranges. Control sharing under **Game controls**. Pausing stops GPS and clears local clues. Other phones can show the last position briefly if disconnected. The clock keeps running. Being found or ending the round stops sharing. Restoring an active game or receiving an extension after your timer has expired requires explicit consent to resume.
- **Map search** — Apple Maps receives searches when you submit them. Search works without GPS access. The saved play zone is visible to the whole room.
- **On this iPhone** — Sound, haptics and keeping the display awake are independent settings. Sharing while locked requires a separate opt-in each round and turns off when sharing pauses. iOS may suspend updates.
- **Room access** — A code selects a Game Center matchmaking group. Anyone can forward it. The app derives a room identity from the local account, a device Keychain secret and the room code. Rejoining requires the same phone and account.
- **Chat and safety** — You can block messages on your phone or report another player to the host, who can remove them. The host relays messages and sees reports. Maps and chat are filtered for each participant. A modified host can access the data it processes. Hosts can change. Play only with people you trust.
- **Storage** — A protected recovery file includes the play zone, identities, game state, scores, recent messages, local blocks and host reports. Live fixes, ranges and trends stay in memory. Leaving or forgetting the room removes the recovery copy. Recovery expires six hours after the last lobby save or thirty minutes after the round ends. Expired copies are cleared when checked.
- **Connectivity** — Automatic handoff, queued commands and retries are best effort. If groups play separately during a network split, one host’s state wins when they reconnect. Private history held only by a lost host can be lost. Keep the results screen open until everyone receives the outcome. This game cannot provide emergency tracking.

## Development

The app compiles `HideAndSeek/Core` directly. Swift Package Manager builds the same source as `SeekCore` on macOS and Linux. No third-party packages or application server are required.

| Location | Responsibility |
| --- | --- |
| `Core/Room.swift`, `Series.swift`, `RoundTemplate.swift` | Teams, timings, moderation, results and room standings |
| `Core/Geometry.swift`, `Radar.swift`, `ClueHistory.swift` | Boundaries, GPS freshness, ranges and trends |
| `Core/Relay.swift`, `Storage.swift` | Replication, retries, election, snapshots and packet encoding |
| `Core/PeerChannel.swift` | Apple CryptoKit room identity, peer authentication and encrypted messages |
| `Core/Practice.swift`, `Invitation.swift` | Local simulation and invite parsing |
| `Platform/` | Session lifecycle, GameKit, Core Location, recovery and sound |
| `UI/` | SwiftUI screens, maps, QR invites and camera |

With Swift 6.2 or later, run the rules and replication suite followed by the session scenario. The scenario substitutes in-memory transport, a controlled clock, GPS, storage and audio for Apple services. On macOS the Swift suite also tests the production CryptoKit channel, including reconnection, identity and packet validation.

```sh
swift test --parallel -Xswiftc -warnings-as-errors
Tests/Integration/run.sh
```

Use **Product → Test** with an iPhone simulator in Xcode. The [GitHub Actions workflow](.github/workflows/ios.yml) runs the Swift suite, simulated sessions, unsigned Release builds for simulator and device, and UI tests for both practice roles, rules, chat, rematches, large text, switching invites, and planning a zone before account sign-in. Each UI run exports the **iPhone-screenshots** artifact for visual review. See the [release checklist](RELEASE_CHECKLIST.md) for checks that require signed devices.
