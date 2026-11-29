import SwiftUI
import VisionKit

/// Full-screen ISBN barcode scanner built on VisionKit's DataScanner.
struct ScannerSheet: View {
    var onFound: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var sweep = false
    @State private var found: String?

    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ISBNScanner { code in
                guard found == nil else { return }
                Haptics.success()
                withAnimation(Theme.spring) { found = code }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onFound(code) }
            }
            .ignoresSafeArea()

            VStack {
                HStack {
                    CircleIconButton(symbol: "xmark") { dismiss() }
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)

                Spacer()

                ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .strokeBorder(found == nil ? Theme.paper.opacity(0.9) : Theme.sage, style: StrokeStyle(lineWidth: 3, dash: found == nil ? [14, 10] : []))
                    if found == nil {
                        Capsule()
                            .fill(LinearGradient(colors: [.clear, Theme.amber, .clear], startPoint: .leading, endPoint: .trailing))
                            .frame(height: 3)
                            .shadow(color: Theme.amber, radius: 8)
                            .padding(.horizontal, 18)
                            .offset(y: sweep ? 70 : -70)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 56, weight: .bold))
                            .foregroundStyle(Theme.sage)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 300, height: 180)
                .animation(Theme.spring, value: found)

                Spacer()

                VStack(spacing: 6) {
                    Text(found.map { "ISBN \($0)" } ?? "Scan a book's barcode")
                        .font(Theme.display(22, .bold))
                        .contentTransition(.opacity)
                    Text(found == nil ? "Usually on the back cover, above the price." : "Looking it up…")
                        .font(Theme.ui(15))
                        .foregroundStyle(Theme.secondaryText)
                }
                .foregroundStyle(Theme.paper)
                .padding(.vertical, 18)
                .padding(.horizontal, 26)
                .glassBackground(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.bottom, 40)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { sweep = true }
        }
    }
}

private struct ISBNScanner: UIViewControllerRepresentable {
    var onFound: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onFound = onFound
        if !scanner.isScanning {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onFound: (String) -> Void
        private var delivered = false

        init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
                let digits = payload.filter(\.isNumber)
                let isISBN = (digits.count == 13 && (digits.hasPrefix("978") || digits.hasPrefix("979"))) || digits.count == 10
                if isISBN && !delivered {
                    delivered = true
                    onFound(digits)
                    return
                }
            }
        }
    }
}
