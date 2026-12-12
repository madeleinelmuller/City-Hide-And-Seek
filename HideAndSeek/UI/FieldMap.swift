import MapKit
import SwiftUI

/// Only the local player and their teammates are supplied to the map.
struct FieldPin: Identifiable {
    let id: String
    let name: String
    let point: Point
    let isMe: Bool
    let stale: Bool
    let color: Color
}

struct FieldMap: View {
    let zone: Zone
    let pins: [FieldPin]
    @State private var camera: MapCameraPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(zone: Zone, pins: [FieldPin]) {
        self.zone = zone
        self.pins = pins
        _camera = State(initialValue: zone.overview)
    }

    var body: some View {
        let visible = pins.filter { $0.point.isValid }
        let me = visible.first(where: \.isMe)
        Map(position: $camera, interactionModes: [.pan, .zoom]) {
            Perimeter(zone: zone)
            ForEach(visible) { pin in
                Annotation(pin.name, coordinate: pin.point.coordinate, anchor: .bottom) {
                    PlayerMarker(pin: pin)
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls { MapScaleView(alignment: .leading) }
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 8) {
                MapTool(title: "Show full zone", icon: "viewfinder") {
                    move(to: zone.overview)
                }
                MapTool(
                    title: me?.stale == true ? "Show my last location" : "Show my location",
                    icon: "location.fill"
                ) {
                    if let me { move(to: .near(me.point)) }
                }
                .disabled(me == nil)
            }
            .padding(12)
        }
        // Teammate updates should never pull the camera away from a user's chosen view.
        .onChange(of: zone) { _, newZone in move(to: newZone.overview) }
    }

    private func move(to position: MapCameraPosition) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { camera = position }
    }
}

private struct PlayerMarker: View {
    let pin: FieldPin

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                if pin.stale { Image(systemName: "clock.fill") }
                Text(pin.isMe ? "You" : pin.name)
                    .lineLimit(1)
                    .frame(maxWidth: 134)
            }
            .font(.system(.caption, design: .rounded, weight: .black))
            .foregroundStyle(pin.isMe ? Color.ink : Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pin.isMe ? Color.volt : Color.ink, in: Capsule())
            .overlay { Capsule().strokeBorder(pin.isMe ? Color.ink : Color.white, lineWidth: 2) }

            Circle()
                .fill(pin.color)
                .frame(width: 17, height: 17)
                .overlay { Circle().strokeBorder(Color.ink, lineWidth: 3) }
                .background(Circle().fill(.white).padding(-2))
        }
        .fixedSize()
        .offset(y: 8.5)  // Center the dot itself on the coordinate.
        .shadow(color: .black.opacity(0.24), radius: 2, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin.isMe ? "You" : pin.name)
        .accessibilityValue(pin.stale ? "Last known location" : "Current location")
    }
}

// MARK: - Zone editor

struct ZoneEditor: View {
    let gps: Positioning
    let existing: Zone?
    let save: (Zone) -> Void

    private enum Mode { case circle, draw }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var camera: MapCameraPosition = .automatic
    @State private var mapCenter: Point?
    @State private var mode = Mode.circle
    @State private var circleCenter: Point?
    @State private var radius = 300.0
    @State private var corners: [Point] = []
    @State private var waitingForGPS = false
    @State private var clearConfirmation = false
    @State private var loaded = false

    // Keep both drafts when changing tools. Only the visible one is saved.
    private var draft: Zone? {
        switch mode {
        case .circle: circleCenter.map { Zone.circle(center: $0, radius: radius) }
        case .draw: corners.isEmpty ? nil : Zone(points: corners)
        }
    }

    var body: some View {
        let zone = draft
        NavigationStack {
            GeometryReader { size in
                if verticalSize == .compact {
                    HStack(spacing: 0) {
                        canvas(zone)
                        ScrollView { controls(zone) }
                            .frame(width: size.size.width * 0.48)
                    }
                } else {
                    VStack(spacing: 0) {
                        canvas(zone)
                        ViewThatFits(in: .vertical) {
                            controls(zone).fixedSize(horizontal: false, vertical: true)
                            ScrollView { controls(zone) }
                        }
                        .frame(maxHeight: size.size.height * 0.6)
                        .layoutPriority(1)
                    }
                }
            }
            .background(Color.paper)
            .navigationTitle("Play zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .onAppear { loadZone() }
        .onChange(of: mode) { _, _ in
            waitingForGPS = false
            if let draft { camera = draft.overview }
        }
        .onChange(of: gps.updatedAt) { _, _ in applyLocation() }
        .sensoryFeedback(.selection, trigger: corners.count)
    }

    private func canvas(_ zone: Zone?) -> some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.zoom, .pan]) {
                if let zone { Perimeter(zone: zone) }
                if mode == .draw {
                    ForEach(Array(corners.enumerated()), id: \.offset) { index, point in
                        Annotation("Corner \(index + 1)", coordinate: point.coordinate) {
                            Text("\(index + 1)")
                                .font(.system(.caption, design: .rounded, weight: .black))
                                .foregroundStyle(Color.ink)
                                .frame(minWidth: 24, minHeight: 24)
                                .background(index == corners.count - 1 ? Color.volt : Color.white, in: Circle())
                                .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
                        }
                        .annotationTitles(.hidden)
                    }
                }
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .mapControls { MapScaleView(alignment: .leading) }
            .onMapCameraChange { context in
                mapCenter = Point(context.camera.centerCoordinate)
                // Keep a new drawing at the user's scale when its first point appears.
                if camera == .automatic { camera = .region(context.region) }
            }
            .onTapGesture { location in
                if let coordinate = proxy.convert(location, from: .local) {
                    place(at: Point(coordinate))
                }
            }
            .overlay {
                Image(systemName: "viewfinder")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(Color.ink)
                    .shadow(color: .white, radius: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 8) {
                    MapTool(title: "Show full zone", icon: "viewfinder") {
                        if let zone { fit(zone) }
                    }
                    .disabled(zone == nil)
                    if mode == .draw {
                        MapTool(title: "Show my location", icon: "location.fill", action: locate)
                    }
                }
                .padding(12)
            }
        }
    }

    private func controls(_ zone: Zone?) -> some View {
        VStack(spacing: 12) {
            Picker("Zone shape", selection: $mode) {
                Text("Circle").tag(Mode.circle)
                Text("Draw").tag(Mode.draw)
            }
            .pickerStyle(.segmented)

            if mode == .circle {
                radiusControl
            }

            let layout =
                textSize >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button {
                    if let mapCenter { place(at: mapCenter) }
                } label: {
                    Label(mode == .circle ? "Map center" : "Add at center", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(mapCenter == nil || (mode == .draw && corners.count == Zone.maximumPointCount))
                if mode == .circle {
                    Button(action: locate) {
                        Label("My location", systemImage: "location.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                } else {
                    Button {
                        _ = corners.popLast()
                    } label: {
                        Label("Undo", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
                    }
                    .disabled(corners.isEmpty)
                    Button(role: .destructive) {
                        clearConfirmation = true
                    } label: {
                        Label("Clear drawing", systemImage: "trash")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 24, minHeight: 44)
                    }
                    .disabled(corners.isEmpty)
                    .confirmationDialog("Clear the drawing?", isPresented: $clearConfirmation) {
                        Button("Clear drawing", role: .destructive) { corners.removeAll() }
                    }
                }
            }
            .buttonStyle(.bordered)
            .tint(Color.signal)
            .font(.system(.subheadline, design: .rounded, weight: .bold))

            Text(instructions(zone))
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                guard let zone, zone.validationError == nil else { return }
                save(zone)
                dismiss()
            } label: {
                Label("Save zone", systemImage: "checkmark")
            }
            .buttonStyle(PlayButtonStyle())
            .disabled(zone == nil || zone?.validationError != nil)
        }
        .padding(16)
        .foregroundStyle(Color.typeInk)
    }

    private var radiusControl: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("Radius").fontWeight(.bold)
            Slider(
                value: $radius, in: 100...2_000, step: 50,
                onEditingChanged: { editing in
                    if !editing, let draft { fit(draft) }
                }
            )
            .accessibilityLabel("Zone radius")
            .accessibilityValue("\(Int(radius)) meters")
            .tint(Color.signal)
            Text("\(Int(radius)) m")
                .monospacedDigit()
                .fontWeight(.heavy)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .sensoryFeedback(.selection, trigger: radius)
    }

    private func instructions(_ zone: Zone?) -> String {
        if waitingForGPS { return gps.problem ?? "Finding your location… You can still tap the map." }
        if mode == .draw {
            if let issue = zone?.validationError { return issue }
            if corners.isEmpty { return "Tap at least three points around the play zone." }
            if corners.count == Zone.maximumPointCount { return "Point limit reached. Undo to make room." }
            return "\(corners.count) corners. Tap to add more or save to share the zone with players."
        }
        if let issue = zone?.validationError { return issue }
        return zone == nil
            ? "Tap the map or choose a center above."
            : "Tap to move the circle. Players will see the saved zone."
    }

    private func loadZone() {
        guard !loaded, let existing else { return }
        loaded = true
        camera = existing.overview
        // Only the outline is stored. Reopen a generated ring as a circle, leaving
        // custom polygons with the same number of vertices editable as drawings.
        let meters = existing.radius.rounded()
        let ring = Zone.circle(center: existing.center, radius: meters)
        if !ring.points.isEmpty, ring.points.count == existing.points.count,
            zip(ring.points, existing.points).allSatisfy({ $0.distance(to: $1) < 0.1 })
        {
            circleCenter = existing.center
            radius = meters
        } else {
            mode = .draw
            corners = existing.points
        }
    }

    private func place(at point: Point) {
        guard point.isValid else { return }
        waitingForGPS = false
        if mode == .circle {
            circleCenter = point
            if let draft { fit(draft) }
        } else if corners.count < Zone.maximumPointCount {
            corners.append(point)
        }
    }

    private func fit(_ zone: Zone) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { camera = zone.overview }
    }

    private func locate() {
        waitingForGPS = true
        gps.start(background: false)
        applyLocation()
    }

    private func applyLocation() {
        guard waitingForGPS, !gps.denied, let point = gps.point, point.isValid,
            let date = gps.updatedAt, abs(date.timeIntervalSinceNow) < 30
        else { return }
        // Use a single fix. Walking afterwards must not silently move the boundary.
        waitingForGPS = false
        if mode == .circle { place(at: point) } else { camera = .near(point) }
    }
}

// MARK: - Shared cartography

extension MapCameraPosition {
    fileprivate static func near(_ point: Point, span: Double = 550) -> MapCameraPosition {
        .region(MKCoordinateRegion(center: point.coordinate, latitudinalMeters: span, longitudinalMeters: span))
    }
}

extension Zone {
    fileprivate var overview: MapCameraPosition {
        .near(center, span: points.count == 1 ? 550 : max(150, radius * 2.8))
    }
}

private struct Perimeter: MapContent {
    let zone: Zone

    var body: some MapContent {
        let coordinates = zone.points.map(\.coordinate)
        if coordinates.count >= 3 {
            MapPolygon(coordinates: coordinates)
                .foregroundStyle(Color.volt.opacity(0.16))
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 6, lineJoin: .round))
            MapPolyline(coordinates: coordinates + coordinates.prefix(1))
                .stroke(Color.volt, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [8, 6]))
        } else if coordinates.count == 2 {
            MapPolyline(coordinates: coordinates)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 6]))
        }
    }
}

private struct MapTool: View {
    let title: String
    let icon: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(Color.ink)
                .frame(width: 44, height: 44)
                .background(Color.volt, in: Circle())
                .overlay { Circle().strokeBorder(Color.ink, lineWidth: 2) }
                .shadow(color: Color.ink, radius: 0, y: 2)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title)
    }
}
