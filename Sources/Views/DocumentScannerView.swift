import SwiftUI
import UIKit
import VisionKit

/// Native VisionKit document camera scanner wrapped cleanly for SwiftUI & Swift 6 strict concurrency.
/// Emits JPEG `[Data]` across isolation boundaries so non-Sendable `UIImage` never crosses actors.
public struct DocumentScannerView: View {
    public let onScanCompleted: ([Data]) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(onScanCompleted: @escaping ([Data]) -> Void) {
        self.onScanCompleted = onScanCompleted
    }

    public var body: some View {
        if VNDocumentCameraViewController.isSupported {
            DocumentCameraRepresentable(
                onScanCompleted: { scannedData in
                    onScanCompleted(scannedData)
                    dismiss()
                },
                onCancel: {
                    dismiss()
                }
            )
            .ignoresSafeArea()
        } else {
            NavigationStack {
                ContentUnavailableView(
                    "Сканер недоступен",
                    systemImage: "camera.viewfinder",
                    description: Text("На этом устройстве не поддерживается аппаратное сканирование документов VisionKit.")
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
            }
        }
    }
}

private struct DocumentCameraRepresentable: UIViewControllerRepresentable {
    let onScanCompleted: ([Data]) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScanCompleted: onScanCompleted, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let onScanCompleted: ([Data]) -> Void
        private let onCancel: () -> Void

        init(
            onScanCompleted: @escaping ([Data]) -> Void,
            onCancel: @escaping () -> Void
        ) {
            self.onScanCompleted = onScanCompleted
            self.onCancel = onCancel
        }

        nonisolated func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var scannedJPEGData: [Data] = []
            scannedJPEGData.reserveCapacity(scan.pageCount)
            for idx in 0..<scan.pageCount {
                let pageImage = scan.imageOfPage(at: idx)
                if let jpeg = pageImage.jpegData(compressionQuality: 0.92) {
                    scannedJPEGData.append(jpeg)
                }
            }
            let sendablePages = scannedJPEGData
            Task { @MainActor in
                self.onScanCompleted(sendablePages)
            }
        }

        nonisolated func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            Task { @MainActor in
                self.onCancel()
            }
        }

        nonisolated func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            Task { @MainActor in
                self.onCancel()
            }
        }
    }
}
