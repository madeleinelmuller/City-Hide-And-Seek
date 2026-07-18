import MapKit
import SwiftUI

struct GameMapView: View {
  let center: CLLocationCoordinate2D
  let boundaryCoordinates: [CLLocationCoordinate2D]
  let players: [Player]
  let currentPlayerId: UUID
  let currentPlayerLocation: CLLocationCoordinate2D?
  let currentPlayerRole: PlayerRole
  let isCompact: Bool

  @State private var cameraPosition: MapCameraPosition

  init(
    center: CLLocationCoordinate2D,
    boundaryCoordinates: [CLLocationCoordinate2D],
    players: [Player],
    currentPlayerId: UUID,
    currentPlayerLocation: CLLocationCoordinate2D?,
    currentPlayerRole: PlayerRole,
    isCompact: Bool = false
  ) {
    self.center = center
    self.boundaryCoordinates = boundaryCoordinates
    self.players = players
    self.currentPlayerId = currentPlayerId
    self.currentPlayerLocation = currentPlayerLocation
    self.currentPlayerRole = currentPlayerRole
    self.isCompact = isCompact
    self._cameraPosition = State(
      initialValue: .region(
        MKCoordinateRegion(
          center: center,
          span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
        )
      ))
  }

  var body: some View {
    Map(position: $cameraPosition) {
      // Boundary polygon
      if boundaryCoordinates.count >= 3 {
        MapPolygon(coordinates: boundaryCoordinates)
          .stroke(.blue.opacity(0.8), lineWidth: 2)
          .foregroundStyle(.blue.opacity(0.08))
      }

      // Do not place a fake "You" pin at the boundary center before a
      // real GPS fix arrives.
      if let currentPlayerLocation {
        Annotation("You", coordinate: currentPlayerLocation) {
          ZStack {
            Circle()
              .fill(.blue.opacity(0.2))
              .frame(width: 30, height: 30)
            Circle()
              .fill(.blue)
              .frame(width: 14, height: 14)
              .overlay(
                Circle()
                  .stroke(.white, lineWidth: 2)
              )
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Your location")
        }
      }

      // Other players — but never reveal the location of an unfound
      // opposing-team player. That would defeat the proximity-pulse
      // mechanic. Teammates are shown live; targets only appear on the
      // map once they've been marked found.
      ForEach(players.filter { shouldShowOnMap($0) }) { player in
        if let loc = player.lastKnownLocation {
          Annotation(player.name, coordinate: loc.clCoordinate) {
            playerPin(for: player)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel(
                player.isFound
                  ? "\(player.name), found player"
                  : "\(player.name), teammate"
              )
          }
        }
      }
    }
    .mapStyle(.standard(pointsOfInterest: .excludingAll))
    .mapControls {
      if !isCompact {
        MapCompass()
        MapUserLocationButton()
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: isCompact ? 20 : 0))
    .onChange(of: center.latitude) { _, _ in
      if isCompact { updateCamera() }
    }
    .onChange(of: center.longitude) { _, _ in
      if isCompact { updateCamera() }
    }
  }

  private func playerPin(for player: Player) -> some View {
    ZStack {
      Circle()
        .fill(pinColor(for: player).opacity(0.25))
        .frame(width: 24, height: 24)
      Circle()
        .fill(pinColor(for: player))
        .frame(width: 12, height: 12)
        .overlay(
          Circle()
            .stroke(.white, lineWidth: 1.5)
        )
    }
  }

  private func pinColor(for player: Player) -> Color {
    if player.isFound { return .gray }
    if player.role != currentPlayerRole { return .red }
    return .green
  }

  /// Map visibility rules: always yourself, always teammates (same role),
  /// and found players (their cover is blown). Hide active targets so the
  /// only way to find them is the proximity pulse on the Find tab.
  private func shouldShowOnMap(_ player: Player) -> Bool {
    guard player.id != currentPlayerId else { return false }
    if player.isFound { return true }
    return player.role == currentPlayerRole
  }

  private func updateCamera() {
    withAnimation(.easeInOut(duration: 0.5)) {
      cameraPosition = .region(
        MKCoordinateRegion(
          center: center,
          span: MKCoordinateSpan(latitudeDelta: 0.012, longitudeDelta: 0.012)
        )
      )
    }
  }
}
