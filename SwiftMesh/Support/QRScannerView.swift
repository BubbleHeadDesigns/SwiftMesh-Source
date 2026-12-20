//
//  QRScannerView.swift
//  SwiftMesh
//
//  Camera-based QR scanning for contact/channel import, iOS only (macOS
//  users paste the URI text instead — see ContactImportView).
//

#if os(iOS)
import SwiftUI
import AVFoundation

/// The camera viewfinder, or a plain explanation when there's no camera
/// or SwiftMesh isn't allowed to use it. It used to be a silent black box
/// in both cases.
struct QRScannerView: View {
    let onScan: (String) -> Void

    private enum CameraAccess {
        case checking, granted, denied, unavailable
    }

    @State private var access: CameraAccess = .checking
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.black
            switch access {
            case .checking:
                ProgressView().tint(.white)
            case .granted:
                QRCameraView(onScan: onScan)
            case .denied:
                notice(
                    "Camera access is off for SwiftMesh. Turn it on in Settings to scan QR codes.",
                    symbol: "camera.fill",
                    showsSettings: true
                )
            case .unavailable:
                notice("No camera is available on this device.", symbol: "camera.fill", showsSettings: false)
            }
        }
        .task { access = await Self.resolveAccess() }
    }

    private func notice(_ text: LocalizedStringKey, symbol: String, showsSettings: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(text)
                .multilineTextAlignment(.center)
            if showsSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .foregroundStyle(.white)
        .padding()
    }

    private static func resolveAccess() async -> CameraAccess {
        guard AVCaptureDevice.default(for: .video) != nil else { return .unavailable }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .granted
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        default:
            return .denied
        }
    }
}

private struct QRCameraView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {}

    final class ScannerViewController: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        private nonisolated(unsafe) let session = AVCaptureSession()
        private var didScan = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard
                let device = AVCaptureDevice.default(for: .video),
                let input = try? AVCaptureDeviceInput(device: device),
                session.canAddInput(input)
            else { return }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.frame = view.bounds
            preview.videoGravity = .resizeAspectFill
            view.layer.addSublayer(preview)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            Task.detached { [session] in session.startRunning() }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            Task.detached { [session] in session.stopRunning() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            (view.layer.sublayers?.first as? AVCaptureVideoPreviewLayer)?.frame = view.bounds
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !didScan,
                  let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue
            else { return }
            didScan = true
            onScan?(value)
        }
    }
}
#endif
