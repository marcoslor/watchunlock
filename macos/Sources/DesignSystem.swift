import SwiftUI
import CoreImage.CIFilterBuiltins
import AppKit

/// Design tokens and view helpers from docs/DESIGN.md §1 (macOS 26, SwiftUI first).
enum WUDesign {
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Radius {
        static let windowContent: CGFloat = 26
        static let card: CGFloat = 20
        static let row: CGFloat = 14
        /// A grouped section in the setup window, like a System Settings form group.
        static let section: CGFloat = 12
        /// Something inside a section, such as the QR code.
        static let inner: CGFloat = 6
    }

    static func qrCodeImage(for string: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let paddedExtent = output.extent.insetBy(dx: -3, dy: -3)
        let whiteBg = CIImage(color: .white).cropped(to: paddedExtent)
        let padded = output.composited(over: whiteBg)
        let scaled = padded.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

extension EnvironmentValues {
    /// True only in `macos/Tests/render-setup.sh`: an offscreen capture never
    /// reaches the window server, which draws Liquid Glass, so the buttons
    /// draw as their bordered stand-ins there. The app never sets it.
    @Entry var wuOffscreenRender = false
}

struct PrimaryActionButtonStyle: ViewModifier {
    @Environment(\.wuOffscreenRender) private var offscreen

    func body(content: Content) -> some View {
        if offscreen {
            content.buttonStyle(.borderedProminent).controlSize(.large)
        } else {
            content.buttonStyle(.glassProminent).controlSize(.large)
        }
    }
}

struct SecondaryActionButtonStyle: ViewModifier {
    @Environment(\.wuOffscreenRender) private var offscreen

    func body(content: Content) -> some View {
        if offscreen {
            content.buttonStyle(.bordered).controlSize(.large)
        } else {
            content.buttonStyle(.glass).controlSize(.large)
        }
    }
}

extension View {
    func wuPrimaryButton() -> some View { modifier(PrimaryActionButtonStyle()) }
    func wuSecondaryButton() -> some View { modifier(SecondaryActionButtonStyle()) }
}
