import SwiftUI
import UIKit
import VisionKit

/// Native VisionKit document camera scanner wrapped cleanly for SwiftUI & Swift 6 strict concurrency.
public struct DocumentScannerView: View {
    public let onScanCompleted: ([UIImage]) -> Void
    @Environment(\.dismiss) private var dismiss

    public init(onScanCompleted: @escaping ([UIImage]) -> Void) {
        self.onScanCompleted = onScanCompleted
    }

    public var body: some View {
        if VNDocumentCameraViewController.isSupported {
            DocumentCameraRepresentable(
                onScanCompleted: { images in
                    onScanCompleted(images)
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
    let onScanCompleted: ([UIImage]) -> Void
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

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let onScanCompleted: @MainActor ([UIImage]) -> Void
        private let onCancel: @MainActor () -> Void

        init(
            onScanCompleted: @escaping @MainActor ([UIImage]) -> Void,
            onCancel: @escaping @MainActor () -> Void
        ) {
            self.onScanCompleted = onScanCompleted
            self.onCancel = onCancel
        }

        nonisolated func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var scannedPages: [UIImage] = []
            scannedPages.reserveCapacity(scan.pageCount)
            for idx in 0..<scan.pageCount {
                scannedPages.append(scan.imageOfPage(at: idx))
            }
            let pagesSnapshot = scannedPages
            Task { @MainActor in
                self.onScanCompleted(pagesSnapshot)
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
