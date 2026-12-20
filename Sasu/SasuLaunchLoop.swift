import SwiftUI
import UIKit

/// Sasu's icon loop: the pawn 歩 with its red dot, turning over to と and back.
/// The launch screen shows its first frame (`LaunchPawn`) at the same size and
/// place, so the cover takes over from the launch screen without a jump.
enum SasuLaunchLoop {
    static let side: CGFloat = 128
    /// Matches the corners cut into `LaunchPawn`.
    static let cornerRadius = side * 0.2237
    /// The loop's 48 frames run at 45/7 frames a second, as on the sites.
    static let frameDuration: TimeInterval = 7.0 / 45.0

    static let frames: [UIImage] = (1...48).compactMap { number in
        let name = String(format: "s%02d", number)
        guard let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "LaunchLoop") else {
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }

    static func makeView() -> UIImageView {
        let view = UIImageView(image: frames.first)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        view.layer.cornerRadius = cornerRadius
        view.layer.cornerCurve = .circular
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Sasu"
        view.accessibilityTraits = .image

        if !UIAccessibility.isReduceMotionEnabled, frames.count > 1 {
            view.animationImages = frames
            view.animationDuration = frameDuration * Double(frames.count)
            view.startAnimating()
        }
        return view
    }
}

/// The loop for SwiftUI's launch cover.
struct SasuLaunchLoopView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIImageView {
        SasuLaunchLoop.makeView()
    }

    func updateUIView(_ uiView: UIImageView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        CGSize(width: SasuLaunchLoop.side, height: SasuLaunchLoop.side)
    }
}
