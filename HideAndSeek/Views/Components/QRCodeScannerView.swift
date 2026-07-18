import AVFoundation
import SwiftUI
import UIKit

/// A small native QR scanner used exclusively for joining a game by code.
/// No frames leave the device; AVFoundation decodes the share code locally.
struct QRCodeScannerView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  let onScan: (String) -> Void

  @State private var cameraUnavailableMessage: String?

  var body: some View {
    NavigationStack {
      ZStack {
        QRCodeScannerController { code in
          onScan(code)
          dismiss()
        } onUnavailable: { message in
          cameraUnavailableMessage = message
        }
        .ignoresSafeArea(edges: .bottom)

        VStack {
          Spacer()
          Text("Hold the code inside the frame")
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(.bottom, 36)
        }
      }
      .navigationTitle("Scan Game Code")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("Cancel") { dismiss() }
        }
      }
      .alert(
        "Camera Unavailable",
        isPresented: Binding(
          get: { cameraUnavailableMessage != nil },
          set: { if !$0 { cameraUnavailableMessage = nil } }
        )
      ) {
        Button("Open Settings") {
          if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            openURL(settingsURL)
          }
          dismiss()
        }
        Button("Cancel", role: .cancel) { dismiss() }
      } message: {
        Text(cameraUnavailableMessage ?? "The camera is unavailable.")
      }
    }
  }
}

private struct QRCodeScannerController: UIViewControllerRepresentable {
  let onCode: (String) -> Void
  let onUnavailable: (String) -> Void

  func makeUIViewController(context: Context) -> CameraScannerViewController {
    let controller = CameraScannerViewController()
    controller.onCode = onCode
    controller.onUnavailable = onUnavailable
    return controller
  }

  func updateUIViewController(_ uiViewController: CameraScannerViewController, context: Context) {}
}

private final class CameraScannerViewController: UIViewController,
  AVCaptureMetadataOutputObjectsDelegate
{
  var onCode: ((String) -> Void)?
  var onUnavailable: ((String) -> Void)?

  private let captureSession = AVCaptureSession()
  private let sessionQueue = DispatchQueue(label: "org.themullers.madeleine.seek.camera-session")
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private var hasScannedCode = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    configureCamera()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = view.bounds
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    sessionQueue.async { [captureSession] in
      guard !captureSession.inputs.isEmpty, !captureSession.isRunning else { return }
      captureSession.startRunning()
    }
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    sessionQueue.async { [captureSession] in
      if captureSession.isRunning {
        captureSession.stopRunning()
      }
    }
  }

  private func configureCamera() {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      setupCaptureSession()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self else { return }
          granted ? self.setupCaptureSession() : self.reportUnavailable()
        }
      }
    case .denied, .restricted:
      reportUnavailable()
    @unknown default:
      reportUnavailable()
    }
  }

  private func setupCaptureSession() {
    sessionQueue.async { [weak self] in
      guard let self else { return }
      guard self.captureSession.inputs.isEmpty,
        let camera = AVCaptureDevice.default(for: .video),
        let input = try? AVCaptureDeviceInput(device: camera),
        self.captureSession.canAddInput(input)
      else {
        self.reportUnavailable()
        return
      }

      let output = AVCaptureMetadataOutput()
      guard self.captureSession.canAddOutput(output) else {
        self.reportUnavailable()
        return
      }

      self.captureSession.beginConfiguration()
      self.captureSession.addInput(input)
      self.captureSession.addOutput(output)
      output.setMetadataObjectsDelegate(self, queue: .main)
      output.metadataObjectTypes = [.qr]
      self.captureSession.commitConfiguration()

      DispatchQueue.main.async { [weak self] in
        guard let self, self.previewLayer == nil else { return }
        let layer = AVCaptureVideoPreviewLayer(session: self.captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = self.view.bounds
        self.view.layer.insertSublayer(layer, at: 0)
        self.previewLayer = layer
        guard self.view.window != nil else { return }
        self.sessionQueue.async { [weak self] in
          guard let self, !self.captureSession.isRunning else { return }
          self.captureSession.startRunning()
        }
      }
    }
  }

  private func reportUnavailable() {
    DispatchQueue.main.async { [weak self] in
      self?.onUnavailable?(
        "Allow camera access in Settings to scan a game code, or enter the six-character code manually."
      )
    }
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !hasScannedCode,
      let readableCode = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
      let value = readableCode.stringValue
    else { return }
    hasScannedCode = true
    sessionQueue.async { [captureSession] in
      if captureSession.isRunning {
        captureSession.stopRunning()
      }
    }
    onCode?(value)
  }
}
