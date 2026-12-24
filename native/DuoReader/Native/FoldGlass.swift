import UIKit
import CoreImage

/// Pictures of a page for the fold: sharp, and two softer copies. Made while nothing is moving.
final class FoldPictures {
    let sharp: CGImage
    private(set) var soft: CGImage?
    private(set) var softer: CGImage?
    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// `whenSoft` runs on the main thread once the softer copies are done.
    init(sharp: CGImage, size: CGSize, whenSoft: @escaping () -> Void) {
        self.sharp = sharp
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Blurred pictures don't need full resolution.
            let full = CIImage(cgImage: sharp)
            let scale = size.width / max(1, full.extent.width)
            let small = full.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            func blurred(_ radius: Double) -> CGImage? {
                let image = small.clampedToExtent().applyingGaussianBlur(sigma: radius)
                return FoldPictures.context.createCGImage(image, from: CGRect(origin: .zero, size: size))
            }
            let a = blurred(4), b = blurred(13)
            DispatchQueue.main.async {
                self?.soft = a
                self?.softer = b
                whenSoft()
            }
        }
    }
}

/// The half of the inner screen that swings as the Duo opens and closes.
///
/// It works like a window: the page stays where it is in space, and the moving glass shows the part
/// of it behind the glass. So the page looks squeezed against your view as the panel tilts, sharp at
/// the spine, softer and darker toward the free edge. (The geometry follows the open-source study of
/// the system's own unfold, github.com/arjunkshah12345-hash/duokit, MIT license.) The other half of
/// the book rests in your hand and never changes.
final class FoldGlass: UIView {
    private struct Pane { let window = CALayer(); let page = CALayer() }
    private let panes = [Pane(), Pane(), Pane()]      // sharp, soft, softer
    private let shade = CAGradientLayer()
    /// A sliver of the page fixed at the spine, so the seam never shows as a dark line.
    private let seam = CALayer()
    /// Distance from your eye to the panel, in panel widths.
    private let eye: CGFloat = 3.75

    init(frame: CGRect, pictures: FoldPictures) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        let b = bounds
        let sliver: CGFloat = 3
        seam.frame = CGRect(x: b.width - sliver, y: 0, width: sliver, height: b.height)
        seam.contentsRect = CGRect(x: 1 - sliver / max(1, b.width), y: 0, width: sliver / max(1, b.width), height: 1)
        layer.addSublayer(seam)
        for (i, pane) in panes.enumerated() {
            pane.window.frame = b
            pane.page.anchorPoint = CGPoint(x: 1, y: 0.5)          // the spine
            pane.page.bounds = b
            pane.page.position = CGPoint(x: b.width, y: b.height / 2)
            pane.page.allowsEdgeAntialiasing = true
            pane.window.addSublayer(pane.page)
            if i > 0 {
                // Each softer copy takes over further from the spine.
                let mask = CAGradientLayer()
                mask.frame = b
                mask.startPoint = CGPoint(x: 1, y: 0.5)
                mask.endPoint = CGPoint(x: 0, y: 0.5)
                mask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor]
                mask.locations = i == 1 ? [0.04, 0.42] : [0.35, 0.95]
                pane.window.mask = mask
            }
            layer.addSublayer(pane.window)
        }
        shade.frame = b
        shade.startPoint = CGPoint(x: 1, y: 0.5)
        shade.endPoint = CGPoint(x: 0, y: 0.5)
        let stops: [CGFloat] = [0, 0.2, 0.4, 0.6, 0.8, 1]
        shade.locations = stops.map { NSNumber(value: Double($0)) }
        shade.colors = stops.map { UIColor(red: 0.03, green: 0.02, blue: 0.015, alpha: 0.9 * pow($0, 1.5)).cgColor }
        layer.addSublayer(shade)
        show(pictures)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ pictures: FoldPictures) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        seam.contents = pictures.sharp
        panes[0].page.contents = pictures.sharp
        panes[1].page.contents = pictures.soft
        panes[2].page.contents = pictures.softer
        CATransaction.commit()
    }

    /// `openness`: 1 flat, 0.5 a right angle.
    func set(openness: CGFloat, curve: CGFloat, shadow: CGFloat) {
        let tilt = max(0, min(1, 1 - openness)) * .pi
        let motion = Self.motion(openness: openness)
        let bend = min(tilt * curve, .pi / 2)
        let across = max(cos(bend), 0.2), toward = sin(bend)
        var t = CATransform3DIdentity
        t.m11 = 1 / across
        t.m14 = -toward / (across * eye * max(1, bounds.width))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for pane in panes { pane.page.transform = t }
        panes[1].window.opacity = Float(min(1, motion * 2.2))
        panes[2].window.opacity = Float(motion)
        shade.opacity = Float(min(1, motion * shadow))
        CATransaction.commit()
    }

    /// 0 flat, 1 at a right angle or less, easing at both ends.
    static func motion(openness: CGFloat) -> CGFloat {
        let t = max(0, min(1, (1 - openness) * 2))
        return t * t * (3 - 2 * t)
    }
}
