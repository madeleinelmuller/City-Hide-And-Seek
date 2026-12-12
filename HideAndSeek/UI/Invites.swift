import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import Vision
import VisionKit

struct InviteSheet: View {
    let code: String
    @AppStorage("com.hideandseek.haptics") private var haptics = true
    @Environment(\.dismiss) private var dismiss
    @State private var qrImage: CGImage?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    pass
                    ShareLink(item: Invitation(code)?.message ?? code, subject: Text("Hide & Seek invite")) {
                        Label("Share invite", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PlayButtonStyle())

                    Button {
                        UIPasteboard.general.string = code
                        copied = true
                    } label: {
                        Label(
                            copied ? "Code copied" : "Copy code",
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.headline)
                        .frame(minHeight: 44)
                    }
                    .foregroundStyle(Color.signal)
                    .sensoryFeedback(.success, trigger: copied) { _, new in haptics && new }
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { copied = false }
                    }
                }
                .frame(maxWidth: 420)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Color.paper)
            .navigationTitle("Invite friends")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task(id: code) { qrImage = Self.render(code) }
    }

    private var pass: some View {
        VStack(spacing: 14) {
            Label("PRIVATE ROOM", systemImage: "lock.fill")
                .font(.system(.caption, design: .rounded, weight: .black))
                .tracking(1.3)
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.volt, in: Capsule())

            if let qrImage {
                Image(decorative: qrImage, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(36)
                    .frame(maxWidth: 260)
                    .background(.white, in: RoundedRectangle(cornerRadius: 22))
                    .accessibilityLabel("Room QR code")
            }

            Line()
                .stroke(style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                .foregroundStyle(Color.typeInk.opacity(0.35))
                .frame(height: 2)

            Text(verbatim: code)
                .font(.system(size: 50, weight: .black, design: .monospaced))
                .tracking(4)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Room code \(code.map(String.init).joined(separator: " "))")

            Text(qrImage == nil ? "Enter this code to join." : "Scan or enter this code to join.")
                .font(.system(.body, design: .rounded, weight: .medium))
                .multilineTextAlignment(.center)
        }
        .padding(22)
        .foregroundStyle(Color.typeInk)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(Color.typeInk, lineWidth: 3) }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }

    private static func render(_ code: String) -> CGImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data((Invitation(code)?.link ?? code).utf8)
        generator.correctionLevel = "M"
        guard let output = generator.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

struct ScanSheet: View {
    let onCode: (String) -> Void
    @AppStorage("com.hideandseek.haptics") private var haptics = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var camera: CameraState = .checking
    @State private var invalid = false
    @State private var found: String?

    private enum CameraState { case checking, ready, denied, unavailable }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    if let found {
                        Label("Found \(found)", systemImage: "checkmark.circle.fill")
                            .font(.system(.title, design: .rounded, weight: .black))
                            .foregroundStyle(Color.signal)
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                    } else {
                        scanner
                        Button("Enter code manually") { dismiss() }
                            .buttonStyle(PlayButtonStyle())
                    }
                }
                .frame(maxWidth: 380)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Color.paper)
            .foregroundStyle(Color.typeInk)
            .navigationTitle("Scan invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task(id: scenePhase) { await checkCamera() }
        .sensoryFeedback(.success, trigger: found) { _, new in haptics && new != nil }
        .task(id: found) {
            guard let found else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            dismiss()
            onCode(found)
        }
    }

    @ViewBuilder private var scanner: some View {
        switch camera {
        case .checking:
            ProgressView("Checking camera access…").padding(.vertical, 50)
        case .ready:
            Color.ink
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    RoomScanner { code in
                        if let code { found = code } else { invalid = true }
                    } unavailable: {
                        camera = .unavailable
                    }
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(Color.volt, lineWidth: 4)
                        .padding(22)
                        .allowsHitTesting(false)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28))
                .accessibilityLabel("Camera viewfinder")
            Text(
                invalid
                    ? "That QR code isn’t a room invite. Try the host’s code."
                    : "Fit the host’s QR code inside the frame."
            )
            .font(.system(.headline, design: .rounded))
            .multilineTextAlignment(.center)
        case .denied, .unavailable:
            ContentUnavailableView {
                Label(
                    camera == .denied ? "Camera access is off" : "Camera unavailable",
                    systemImage: "camera.fill")
            } description: {
                Text("You can still join with the host’s six-character code.")
            } actions: {
                if camera == .denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("Open Settings") { openURL(settings) }
                        .foregroundStyle(Color.signal)
                }
            }
        }
    }

    private func checkCamera() async {
        camera = .checking
        guard scenePhase == .active, found == nil else { return }
        guard DataScannerViewController.isSupported else {
            camera = .unavailable
            return
        }
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        guard !Task.isCancelled else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: camera = DataScannerViewController.isAvailable ? .ready : .unavailable
        case .denied: camera = .denied
        default: camera = .unavailable
        }
    }
}

private struct RoomScanner: UIViewControllerRepresentable {
    let result: (String?) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        scanner.delegate = context.coordinator
        Task { @MainActor [weak scanner] in
            guard let scanner, scanner.delegate != nil else { return }
            do { try scanner.startScanning() } catch { unavailable() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    final class Coordinator: DataScannerViewControllerDelegate {
        let parent: RoomScanner

        init(parent: RoomScanner) { self.parent = parent }

        func dataScanner(
            _ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            guard scanner.isScanning else { return }
            for case .barcode(let barcode) in items {
                if let raw = barcode.payloadStringValue, let code = Invitation(raw)?.code {
                    scanner.stopScanning()
                    parent.result(code)
                    return
                }
            }
            parent.result(nil)
        }

        func dataScanner(
            _ scanner: DataScannerViewController,
            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
        ) {
            parent.unavailable()
        }
    }
}
