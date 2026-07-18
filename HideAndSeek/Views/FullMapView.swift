import SwiftUI
import MapKit

struct FullMapView: View {
    @ObservedObject var gameVM: GameViewModel

    var body: some View {
        ZStack(alignment: .top) {
            GameMapView(
                center: gameVM.mapCenter,
                boundaryCoordinates: gameVM.boundaryCoordinates,
                players: gameVM.game.players,
                currentPlayerId: gameVM.currentPlayer.id,
                currentPlayerLocation: gameVM.currentPlayer.lastKnownLocation?.clCoordinate,
                currentPlayerRole: gameVM.currentPlayer.role,
                isCompact: false
            )
            .ignoresSafeArea()

            // Floating header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Map")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text(gameVM.gameTimeString)
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // Legend — targets are deliberately hidden from the map
                // (use the Find tab's proximity pulse), so only show colors
                // that are actually rendered.
                HStack(spacing: 12) {
                    legendItem(color: .blue, label: "You")
                    legendItem(color: .green, label: "Team")
                    legendItem(color: .gray, label: "Found")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 16)
            .padding(.top, 4)
        }
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }
}
