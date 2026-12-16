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
    var accuracy: Double? = nil

    var gpsRadius: Double? {
        guard isMe, !stale, let accuracy, accuracy.isFinite, accuracy > 0 else { return nil }
        return accuracy
    }
}

struct FieldMap: View {
    let zone: Zone
    let pins: [FieldPin]
    var onFieldTap: ((Point) -> Void)?
    @State private var camera: MapCameraPosition
    @State private var following = false
    @State private var aerial = false
    @State private var mapCenter: Point?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(zone: Zone, pins: [FieldPin], onFieldTap: ((Point) -> Void)? = nil) {
        self.zone = zone
        self.pins = pins
        self.onFieldTap = onFieldTap
        _camera = State(initialValue: zone.overview)
    }

    var body: some View {
        let visible = pins.filter { $0.point.isValid }
        let me = visible.first(where: \.isMe)
        let followPoint = me?.stale == false ? me?.point : nil
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.pan, .zoom]) {
                if let me, let radius = me.gpsRadius {
                    MapCircle(center: me.point.coordinate, radius: radius)
                        .foregroundStyle(Color.blue.opacity(0.18))
                        .stroke(Color.blue.opacity(0.85), lineWidth: 1.5)
                }
                Perimeter(zone: zone)
                ForEach(visible) { pin in
                    // Separate labels when players gather at the same spot.
                    Annotation(
                        pin.isMe ? "You" : pin.name, coordinate: pin.point.coordinate,
                        anchor: pin.isMe ? .bottom : .top
                    ) {
                        PlayerMarker(pin: pin)
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(.field(aerial: aerial))
            .mapControls { MapScaleView(alignment: .leading) }
            .onMapCameraChange { context in
                mapCenter = Point(context.camera.centerCoordinate)
            }
            .gesture(
                SpatialTapGesture(count: 1).onEnded { tap in
                    guard let onFieldTap, let coordinate = proxy.convert(tap.location, from: .local) else { return }
                    let point = Point(coordinate)
                    if point.isValid { onFieldTap(point) }
                },
                isEnabled: onFieldTap != nil
            )
            .accessibilityActions {
                if let onFieldTap, let mapCenter, mapCenter.isValid {
                    Button("Move to map center") { onFieldTap(mapCenter) }
                }
            }
        }
        .overlay(alignment: .bottomLeading) { MapLayers(aerial: $aerial) }
        .overlay(alignment: .topTrailing) {
            VStack(spacing: 8) {
                MapTool(title: "Show full zone", icon: "viewfinder") {
                    following = false
                    move(to: zone.overview)
                }
                MapTool(
                    title: following
                        ? "Stop following me"
                        : (me?.stale == true ? "Show my last location" : "Follow my location"),
                    icon: following ? "location.fill" : "location",
                    active: following
                ) {
                    guard let me else { return }
                    if following {
                        following = false
                    } else {
                        following = !me.stale
                        move(to: .near(me.point, span: 240))
                    }
                }
                .disabled(me == nil)
            }
            .padding(12)
        }
        // Follow only by request. A manual pan or zoom always takes precedence.
        .onChange(of: camera.positionedByUser) { _, manual in
            if manual { following = false }
        }
        .onChange(of: followPoint) { _, point in
            guard following else { return }
            guard let point, !camera.positionedByUser else {
                following = false
                return
            }
            move(to: .near(point, span: 240))
        }
        .onChange(of: zone) { _, newZone in
            following = false
            move(to: newZone.overview)
        }
    }

    private func move(to position: MapCameraPosition) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { camera = position }
    }
}

private struct PlayerMarker: View {
    let pin: FieldPin

    var body: some View {
        VStack(spacing: 0) {
            if !pin.isMe { dot }
            HStack(spacing: 5) {
                if pin.stale { Image(systemName: "clock.fill") }
                Text(pin.isMe ? "You" : pin.name)
                    .lineLimit(1)
                    .frame(maxWidth: 134)
                if let accuracy = pin.gpsRadius {
                    Text("±\(accuracy.rounded(.up).formatted()) m").monospacedDigit()
                }
            }
            .font(.system(.caption, design: .rounded, weight: .black))
            .foregroundStyle(pin.isMe || pin.stale ? Color.ink : Color.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pin.stale ? Color.white : (pin.isMe ? Color.volt : Color.ink), in: Capsule())
            .overlay { Capsule().strokeBorder(pin.isMe || pin.stale ? Color.ink : Color.white, lineWidth: 2) }
            if pin.isMe { dot }
        }
        .fixedSize()
        .offset(y: pin.isMe ? 9 : -9)  // Center the dot itself on the coordinate.
        .shadow(color: .black.opacity(0.24), radius: 2, y: 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin.isMe ? "You" : pin.name)
        .accessibilityValue(locationDescription)
    }

    private var dot: some View {
        Circle()
            .fill(pin.stale ? Color.white : pin.color)
            .frame(width: 18, height: 18)
            .overlay { Circle().strokeBorder(Color.ink, lineWidth: 3) }
            .background(Circle().fill(.white).padding(-2))
    }

    private var locationDescription: String {
        if let accuracy = pin.gpsRadius {
            return "Estimated GPS accuracy, \(accuracy.rounded(.up).formatted()) meters"
        }
        return pin.stale ? "Last known location" : "Current location"
    }
}

// MARK: - Zone editor

struct ZoneEditor: View {
    let gps: Positioning
    let existing: Zone?
    let releaseLocation: () -> Void
    var planning = false
    let save: (Zone) -> Void

    private enum Mode { case circle, draw }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("com.hideandseek.haptics") private var haptics = true

    @State private var camera: MapCameraPosition = .automatic
    @State private var mapCenter: Point?
    @State private var mode = Mode.circle
    @State private var circleCenter: Point?
    @State private var radius = 300.0
    @State private var corners: [Point] = []
    @State private var undone: [Point] = []
    @State private var searching = false
    @State private var aerial = false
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
                        ScrollView {
                            searchButton
                            controls(zone)
                        }
                        .frame(width: size.size.width * 0.48)
                    }
                } else {
                    VStack(spacing: 0) {
                        searchButton
                        canvas(zone)
                        ViewThatFits(in: .vertical) {
                            controls(zone).fixedSize(horizontal: false, vertical: true)
                            ScrollView { controls(zone) }
                        }
                        .frame(maxHeight: size.size.height * 0.54)
                        .layoutPriority(1)
                    }
                }
            }
            .background(Color.paper)
            .navigationTitle(planning ? "Plan a play zone" : "Play zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("zone.cancel")
                }
            }
        }
        .sheet(isPresented: $searching) {
            PlaceSearch(setsCenter: mode == .circle) { point in
                // A search in draw mode explores a location without changing the outline.
                if mode == .circle { place(at: point) } else { camera = .near(point) }
            }
        }
        .onAppear { loadZone() }
        .onChange(of: mode) { _, _ in
            finishLocationRequest()
            if let draft { camera = draft.overview }
        }
        .onChange(of: camera) { _, position in
            if position.positionedByUser { finishLocationRequest() }
        }
        .onChange(of: gps.updatedAt) { _, _ in applyLocation() }
        .sensoryFeedback(.selection, trigger: corners.count) { _, _ in haptics }
    }

    private var searchButton: some View {
        Button {
            finishLocationRequest()
            searching = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.signal)
                Text(textSize.isAccessibilitySize ? "Search" : "Search places or addresses")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .font(.system(.subheadline, design: .rounded, weight: .bold))
            .foregroundStyle(Color.typeInk)
            .padding(.horizontal, 15)
            .frame(maxWidth: .infinity, minHeight: 46)
            .framed(18)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityLabel("Search places or addresses")
        .accessibilityHint("Search Apple Maps without turning on location access.")
        .accessibilityIdentifier("zone.search")
    }

    private func canvas(_ zone: Zone?) -> some View {
        MapReader { proxy in
            Map(position: $camera, interactionModes: [.zoom, .pan]) {
                if let zone { Perimeter(zone: zone) }
                if mode == .circle, let circleCenter {
                    Annotation("Circle center", coordinate: circleCenter.coordinate) {
                        Circle().fill(Color.volt)
                            .frame(width: 14, height: 14)
                            .overlay { Circle().strokeBorder(Color.ink, lineWidth: 3) }
                            .background(Circle().fill(.white).padding(-1))
                    }
                    .annotationTitles(.hidden)
                }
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
            .mapStyle(.field(aerial: aerial))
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
            .overlay(alignment: .bottomLeading) { MapLayers(aerial: $aerial) }
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 8) {
                    MapTool(title: "Show full zone", icon: "viewfinder") {
                        finishLocationRequest()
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
            .accessibilityIdentifier("zone.shape")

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
                .accessibilityIdentifier("zone.center")
                .disabled(mapCenter == nil || (mode == .draw && corners.count == Zone.maximumPointCount))
                if mode == .circle {
                    Button(action: locate) {
                        Label("My location", systemImage: "location.fill")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                } else {
                    drawingTools
                }
            }
            .buttonStyle(.bordered)
            .tint(Color.signal)
            .font(.system(.subheadline, design: .rounded, weight: .bold))

            Text(instructions(zone))
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .foregroundStyle(
                    zone?.validationError != nil && corners.count >= 3 ? Color.warningInk : Color.typeInk
                )
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                guard let zone, zone.validationError == nil else { return }
                save(zone)
                dismiss()
            } label: {
                Label(planning ? "Use this zone" : "Save zone", systemImage: "checkmark")
            }
            .buttonStyle(PlayButtonStyle())
            .disabled(zone == nil || zone?.validationError != nil)
            .accessibilityIdentifier("zone.save")
        }
        .padding(16)
        .foregroundStyle(Color.typeInk)
    }

    private var drawingTools: some View {
        HStack(spacing: 6) {
            Button("Undo corner", systemImage: "arrow.uturn.backward") {
                if let point = corners.popLast() { undone.append(point) }
            }
            .disabled(corners.isEmpty)
            Button("Redo corner", systemImage: "arrow.uturn.forward") {
                if let point = undone.popLast() { corners.append(point) }
            }
            .disabled(undone.isEmpty)
            Button("Clear drawing", systemImage: "trash", role: .destructive) {
                clearConfirmation = true
            }
            .disabled(corners.isEmpty)
            .confirmationDialog("Clear the drawing?", isPresented: $clearConfirmation) {
                Button("Clear drawing", role: .destructive) {
                    corners.removeAll()
                    undone.removeAll()
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(MapEditStyle())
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
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.mintSky, in: Capsule())
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .sensoryFeedback(.selection, trigger: radius) { _, _ in haptics }
    }

    private func instructions(_ zone: Zone?) -> String {
        if waitingForGPS { return gps.problem ?? "Finding your location… You can still tap the map." }
        if mode == .draw {
            if corners.count < 3 {
                return "\(corners.count) of 3 corners. Tap around the play area to draw its boundary."
            }
            if let issue = zone?.validationError { return issue }
            if corners.count == Zone.maximumPointCount { return "Point limit reached. Undo to make room." }
            return planning
                ? "\(corners.count) corners. Only you can see this draft."
                : "\(corners.count) corners. Tap to add more or save to share the zone."
        }
        if let issue = zone?.validationError { return issue }
        return zone == nil
            ? "Pick a safe public area. Search or tap the map to set the center."
            : planning
                ? "Tap to move the circle. Only you can see this draft."
                : "Tap to move the circle. Players will see the saved zone."
    }

    private func loadZone() {
        guard !loaded, let existing else { return }
        loaded = true
        camera = existing.overview
        if existing.isCircle {
            circleCenter = existing.center
            radius = min(2_000, max(100, existing.radius.rounded()))
        } else {
            mode = .draw
            corners = existing.points
        }
    }

    private func place(at point: Point) {
        guard point.isValid else { return }
        finishLocationRequest()
        if mode == .circle {
            circleCenter = point
            if let draft { fit(draft) }
        } else if corners.count < Zone.maximumPointCount {
            corners.append(point)
            undone.removeAll()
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

    private func finishLocationRequest() {
        guard waitingForGPS else { return }
        waitingForGPS = false
        // The session may still need GPS for an independent check-in.
        releaseLocation()
    }

    private func applyLocation() {
        guard waitingForGPS, !gps.denied, let point = gps.point, point.isValid,
            let date = gps.updatedAt, abs(date.timeIntervalSinceNow) < 30
        else { return }
        // Use a single fix. Walking afterwards must not silently move the boundary.
        finishLocationRequest()
        if mode == .circle { place(at: point) } else { camera = .near(point) }
    }
}

private struct MapEditStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.warningInk : Color.signal)
            .frame(width: 44, height: 44)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

// MARK: - Place search

/// Query text and results live only in this sheet. Only a chosen point reaches the editor.
private struct PlaceSearch: View {
    let setsCenter: Bool
    let choose: (Point) -> Void

    private struct Place: Identifiable {
        let id = UUID()
        let name: String
        let address: String?
        let point: Point

        init?(_ item: MKMapItem) {
            point = Point(item.location.coordinate)
            guard point.isValid else { return nil }
            let full =
                item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true)
                ?? item.address?.fullAddress
            guard let title = item.name ?? item.address?.shortAddress ?? full else { return nil }
            name = title
            address = full == title ? nil : full
        }
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool
    @AccessibilityFocusState private var readingResults: Bool
    @State private var query = ""
    @State private var pending: MKLocalSearch?
    @State private var results: [Place] = []
    @State private var failure: String?

    private var searchText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField.padding(16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if pending != nil {
                            ProgressView("Searching Apple Maps…").frame(maxWidth: .infinity)
                        } else if let failure {
                            Label(failure, systemImage: "exclamationmark.circle")
                                .foregroundStyle(Color.warningInk)
                                .accessibilityFocused($readingResults)
                            Button("Search again", systemImage: "arrow.clockwise", action: submit)
                                .buttonStyle(.bordered)
                        } else if results.isEmpty {
                            Label("Find a public play area", systemImage: "tree.fill")
                                .font(.system(.headline, design: .rounded, weight: .bold))
                            Text("Try a park, landmark or street address. Include the city to narrow the search.")
                                .note()
                        } else {
                            resultList
                        }

                        Divider()
                        Text(
                            "Apple Maps receives your search when you submit it. Players see only the zone you save."
                        )
                        .note()
                        if let url = URL(string: "https://www.apple.com/legal/privacy/data/en/apple-maps/") {
                            Link("Apple Maps & Privacy", destination: url)
                                .font(.footnote.bold())
                                .frame(minHeight: 44)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .foregroundStyle(Color.typeInk)
            .tint(Color.signal)
            .background(Color.paper)
            .navigationTitle("Find a place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .onAppear { typing = true }
        .onDisappear { reset() }
    }

    private var searchField: some View {
        HStack(spacing: 4) {
            TextField("Place or address", text: Binding(get: { query }, set: editQuery))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(.search)
                .onSubmit(submit)
                .focused($typing)
                .accessibilityIdentifier("zone.query")
            if !query.isEmpty {
                Button {
                    editQuery("")
                    typing = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Clear search")
            }
            Button(action: submit) {
                Image(systemName: "magnifyingglass")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .frame(width: 44, height: 44)
                    .background(Color.volt, in: Circle())
            }
            .opacity(searchText.isEmpty || pending != nil ? 0.45 : 1)
            .disabled(searchText.isEmpty || pending != nil)
            .accessibilityLabel("Search Apple Maps")
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .framed(22)
    }

    @ViewBuilder private var resultList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Apple Maps").font(.caption.bold()).foregroundStyle(Color.signal)
            Text(setsCenter ? "Choose a circle center" : "Choose where to draw")
                .font(.system(.headline, design: .rounded, weight: .bold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($readingResults)
        ForEach(results) { place in
            Button {
                choose(place.point)
                dismiss()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "mappin.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Color.signal)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(place.name).font(.headline)
                        if let address = place.address { Text(address).note() }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .padding(14)
                .framed(16)
            }
            .buttonStyle(.plain)
            .accessibilityHint(setsCenter ? "Moves your circle here." : "Moves the map and keeps your corners.")
        }
    }

    private func editQuery(_ text: String) {
        guard text != query else { return }
        query = text
        reset()
    }

    private func submit() {
        guard !searchText.isEmpty, pending == nil else { return }
        typing = false
        reset()
        // No location request, map region, player identifiers or room data accompany the query.
        let request = MKLocalSearch.Request(naturalLanguageQuery: searchText)
        request.resultTypes = [.address, .pointOfInterest, .physicalFeature]
        let operation = MKLocalSearch(request: request)
        pending = operation
        operation.start { [weak operation] response, error in
            // An edited query or a closed sheet may have canceled this request.
            guard let operation, pending === operation else { return }
            pending = nil
            results = response?.mapItems.compactMap(Place.init) ?? []
            if results.isEmpty {
                if error == nil || (error as? MKError)?.code == .placemarkNotFound {
                    failure = "No matches. Include a city or try a different place."
                } else {
                    failure = "Apple Maps couldn’t complete the search. Check your connection or try again later."
                }
            }
            readingResults = true
        }
    }

    private func reset() {
        let previous = pending
        pending = nil
        previous?.cancel()
        results = []
        failure = nil
        readingResults = false
    }
}

// MARK: - Shared cartography

extension MapStyle {
    fileprivate static func field(aerial: Bool) -> MapStyle {
        if aerial { return .hybrid(elevation: .flat, pointsOfInterest: .excludingAll) }
        return .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll)
    }
}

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
        let accent = zone.validationError == nil ? Color.volt : Color.tangerine
        if zone.isCircle {
            MapCircle(center: zone.center.coordinate, radius: zone.radius)
                .foregroundStyle(accent.opacity(0.13))
                .stroke(Color.ink, lineWidth: 6)
            MapCircle(center: zone.center.coordinate, radius: zone.radius)
                .foregroundStyle(.clear)
                .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [8, 6]))
        } else if coordinates.count >= 3 {
            MapPolygon(coordinates: coordinates)
                .foregroundStyle(accent.opacity(0.13))
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 6, lineJoin: .round))
            MapPolyline(coordinates: coordinates + coordinates.prefix(1))
                .stroke(accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [8, 6]))
        } else if coordinates.count == 2 {
            MapPolyline(coordinates: coordinates)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 6]))
        }
    }
}

private struct MapLayers: View {
    @Binding var aerial: Bool

    var body: some View {
        MapTool(
            title: aerial ? "Show street map" : "Show satellite map",
            icon: aerial ? "map.fill" : "square.2.layers.3d",
            active: aerial
        ) {
            aerial.toggle()
        }
        // Reserve the bottom edge for MapKit's attribution and legal link.
        .padding(.leading, 12)
        .padding(.bottom, 36)
    }
}

private struct MapTool: View {
    let title: String
    let icon: String
    var active = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .heavy))
                .foregroundStyle(active ? Color.volt : Color.ink)
                .frame(width: 44, height: 44)
                .background(active ? Color.ink : Color.white, in: Circle())
                .overlay { Circle().strokeBorder(active ? Color.volt : Color.ink, lineWidth: 2) }
                .shadow(color: Color.ink.opacity(0.28), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityLabel(title)
    }
}
