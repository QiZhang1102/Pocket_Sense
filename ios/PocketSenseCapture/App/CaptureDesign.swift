import AVFoundation
import SwiftUI
import UIKit

enum Palette {
    static let paper = Color(red: 0.97, green: 0.97, blue: 0.94)
    static let ink = Color(red: 0.07, green: 0.18, blue: 0.16)
    static let secondary = Color(red: 0.26, green: 0.34, blue: 0.31)
    static let teal = Color(red: 0.02, green: 0.42, blue: 0.37)
    static let lime = Color(red: 0.82, green: 0.94, blue: 0.49)
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var cameraLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.cameraLayer.session = session
        view.cameraLayer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: PreviewView, context: Context) {
        if let connection = view.cameraLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }
}

// A carton illustration for the idle viewfinder. Real readings use the captured photo.
struct FieldIllustration: View {
    var body: some View {
        Canvas { c, size in
            let w = size.width, h = size.height
            func polygon(_ points: [(CGFloat, CGFloat)], _ color: Color) {
                var path = Path()
                for (i, p) in points.enumerated() {
                    let point = CGPoint(x: w * p.0, y: h * p.1)
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                path.closeSubpath()
                c.fill(path, with: .color(color))
            }
            let bg = CGRect(origin: .zero, size: size)
            c.fill(Path(bg), with: .linearGradient(.init(colors: [
                Color(red: 0.89, green: 0.85, blue: 0.72),
                Color(red: 0.67, green: 0.73, blue: 0.61)
            ]), startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
            polygon([(0.27,0.72),(0.62,0.95),(0.88,0.82),(0.5,0.62)], .black.opacity(0.12))
            polygon([(0.28,0.22),(0.56,0.32),(0.56,0.88),(0.28,0.74)], Color(red: 0.78, green: 0.37, blue: 0.23))
            polygon([(0.56,0.32),(0.72,0.20),(0.72,0.75),(0.56,0.88)], Color(red: 0.61, green: 0.27, blue: 0.18))
            polygon([(0.28,0.22),(0.45,0.11),(0.72,0.20),(0.56,0.32)], Color(red: 0.95, green: 0.78, blue: 0.56))
            polygon([(0.28,0.56),(0.56,0.67),(0.56,0.79),(0.28,0.66)], Color(red: 0.94, green: 0.84, blue: 0.63))
            polygon([(0.56,0.67),(0.72,0.56),(0.72,0.66),(0.56,0.79)], Color(red: 0.81, green: 0.69, blue: 0.49))
        }
        .accessibilityHidden(true)
    }
}

struct FramingMark: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l = min(rect.width, rect.height) * 0.16
        for (x,y,sx,sy): (CGFloat,CGFloat,CGFloat,CGFloat) in [(rect.minX,rect.minY,1,1),(rect.maxX,rect.minY,-1,1),(rect.maxX,rect.maxY,-1,-1),(rect.minX,rect.maxY,1,-1)] {
            p.move(to: CGPoint(x:x + sx*l,y:y))
            p.addLine(to: CGPoint(x:x,y:y))
            p.addLine(to: CGPoint(x:x,y:y + sy*l))
        }
        return p
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .background(disabled ? Palette.secondary : Palette.teal, in: RoundedRectangle(cornerRadius: 14))
        .disabled(disabled)
    }
}

struct PaperCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct FilesExporter: UIViewControllerRepresentable {
    let url: URL
    let finished: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ view: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: () -> Void
        init(finished: @escaping () -> Void) { self.finished = finished }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finished() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finished() }
    }
}
