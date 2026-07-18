import CoreLocation
import MapKit
import SwiftUI

/// Full-screen map where the host taps to lay down boundary vertices.
///
/// Tap to drop points, use Undo to remove the last, or create a 300m circle
/// around the current location as a fast default.
struct BoundarySetupView: View {
  @ObservedObject var gameVM: GameViewModel
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var locationService = LocationService.shared
  @State private var cameraPosition: MapCameraPosition = .automatic
  @State private var workingPoints: [CLLocationCoordinate2D] = []
  @State private var boundaryError: String?

  private let maximumPointCount = 64

  var body: some View {
    NavigationStack {
      ZStack(alignment: .bottom) {
        MapReader { proxy in
          Map(position: $cameraPosition) {
            UserAnnotation()

            // In-progress polygon
            if workingPoints.count >= 3 {
              MapPolygon(coordinates: workingPoints)
                .stroke(.blue.opacity(0.9), lineWidth: 2.5)
                .foregroundStyle(.blue.opacity(0.12))
            } else if workingPoints.count == 2 {
              MapPolyline(coordinates: workingPoints)
                .stroke(.blue.opacity(0.8), lineWidth: 2.5)
            }

            // Visible vertices
            ForEach(Array(workingPoints.enumerated()), id: \.offset) { idx, coord in
              Annotation("\(idx + 1)", coordinate: coord) {
                ZStack {
                  Circle()
                    .fill(.white)
                    .frame(width: 28, height: 28)
                    .shadow(radius: 3)
                  Circle()
                    .stroke(.blue, lineWidth: 3)
                    .frame(width: 28, height: 28)
                  Text("\(idx + 1)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.blue)
                }
              }
            }
          }
          .mapStyle(.standard(pointsOfInterest: .excludingAll))
          .mapControls {
            MapUserLocationButton()
            MapCompass()
          }
          .onTapGesture { location in
            if let coord = proxy.convert(location, from: .local) {
              guard CLLocationCoordinate2DIsValid(coord) else {
                boundaryError = "That point could not be added. Try a different place on the map."
                return
              }
              guard workingPoints.count < maximumPointCount else {
                boundaryError =
                  "A boundary can contain up to \(maximumPointCount) points. Use Undo or Clear before adding more."
                return
              }
              withAnimation(.easeInOut(duration: 0.2)) {
                workingPoints.append(coord)
              }
              HapticsService.shared.pingTap()
            }
          }
        }
        .ignoresSafeArea(edges: .bottom)

        // Floating instructions + controls
        VStack(spacing: 12) {
          instructionsBanner
          controlBar
        }
        .padding(16)
      }
      .navigationTitle("Draw Boundary")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button("Done") {
            commit()
          }
          .fontWeight(.semibold)
          .disabled(workingPoints.count < 3)
        }
      }
      .onAppear {
        locationService.requestPermission()
        if let loc = locationService.currentLocation {
          cameraPosition = .region(
            MKCoordinateRegion(
              center: loc.coordinate,
              span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
            )
          )
        }
        workingPoints = gameVM.boundaryCoordinates
      }
      .alert(
        "Boundary Unavailable",
        isPresented: Binding(
          get: { boundaryError != nil },
          set: { if !$0 { boundaryError = nil } }
        )
      ) {
        Button("OK", role: .cancel) { boundaryError = nil }
      } message: {
        Text(boundaryError ?? "Try again after your location is available.")
      }
    }
  }

  // MARK: - Pieces

  private var instructionsBanner: some View {
    HStack(spacing: 10) {
      Image(systemName: "hand.tap.fill")
      Text(
        workingPoints.count < 3
          ? "Tap the map to place points (3+ needed)."
          : "\(workingPoints.count) points. Add more, or tap Done."
      )
      .font(.system(size: 13, weight: .medium, design: .rounded))
      Spacer()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
  }

  private var controlBar: some View {
    HStack(spacing: 10) {
      Button {
        _ = workingPoints.popLast()
        HapticsService.shared.pingTap()
      } label: {
        Label("Undo", systemImage: "arrow.uturn.backward")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .glassEffect(.regular.interactive(), in: .capsule)
      }
      .disabled(workingPoints.isEmpty)

      Button {
        workingPoints.removeAll()
        HapticsService.shared.pingTap()
      } label: {
        Label("Clear", systemImage: "trash")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .glassEffect(.regular.interactive(), in: .capsule)
      }
      .disabled(workingPoints.isEmpty)

      Spacer()

      Button {
        useCircle()
      } label: {
        Label("Circle", systemImage: "circle.dashed")
          .font(.system(size: 14, weight: .semibold, design: .rounded))
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .glassEffect(.regular.interactive(), in: .capsule)
      }
    }
  }

  private func useCircle() {
    guard let center = locationService.currentLocation?.coordinate else {
      boundaryError =
        locationService.locationError
        ?? "Your current location is not available yet. Check Location access and try again."
      locationService.requestPermission()
      return
    }
    let radius: Double = 300
    let latPerMeter = 1.0 / 111_111.0
    let longitudeScale = max(abs(cos(center.latitude * .pi / 180)), 0.01)
    let lonPerMeter = 1.0 / (111_111.0 * longitudeScale)
    let sides = 16
    workingPoints = (0..<sides).map { i in
      let theta = Double(i) * 2 * .pi / Double(sides)
      return CLLocationCoordinate2D(
        latitude: center.latitude + sin(theta) * radius * latPerMeter,
        longitude: center.longitude + cos(theta) * radius * lonPerMeter
      )
    }
  }

  private func commit() {
    gameVM.boundaryPoints = workingPoints
    gameVM.finalizeBoundary()
    dismiss()
  }
}
