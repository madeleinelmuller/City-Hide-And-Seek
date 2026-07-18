import SwiftUI

/// Renders a share code as a QR image with caching so re-renders don't
/// re-run Core Image.
struct QRCodeView: View {
    let code: String
    var tint: Color = .primary

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20)
                .fill(.white)

            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                    .accessibilityLabel("QR code for share code \(code)")
            } else {
                ProgressView()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: code) {
            image = QRCodeService.image(from: code)
        }
    }
}

#Preview {
    QRCodeView(code: "ABC123")
        .frame(width: 240, height: 240)
        .padding()
}
