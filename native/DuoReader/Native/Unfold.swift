import SwiftUI
import UIKit

/// The Duo's inner screen, remembered while the phone is folded, so the pages can be laid out
/// for it before it turns on.
enum InnerScreen {
    /// The outer screen is about 466×678 points, the inner one 890×626.
    static func isFolded(_ size: CGSize) -> Bool { max(size.width, size.height) < 760 }

    /// The size the pages had the last time the Duo was open.
    static var size: CGSize {
        let d = UserDefaults.standard
        let w = d.double(forKey: "innerWidth"), h = d.double(forKey: "innerHeight")
        return w > 100 && h > 100 ? CGSize(width: w, height: h) : CGSize(width: 890, height: 626)
    }
    static var safeTop: CGFloat { CGFloat(UserDefaults.standard.double(forKey: "innerSafeTop")) }
    static var spread: Bool { size.width > size.height }

    static func remember(_ size: CGSize, safeTop: CGFloat) {
        let d = UserDefaults.standard
        d.set(Double(size.width), forKey: "innerWidth")
        d.set(Double(size.height), forKey: "innerHeight")
        d.set(Double(safeTop), forKey: "innerSafeTop")
    }
}

/// Opening the Duo, the way the system does it: the inner screen starts with exactly what the
/// outer one was showing, in the same place under your thumb (the cover, on the right half),
/// while the other half comes up out of the dark. As your hand opens the phone the cover goes
/// soft like frosted glass and clears into the pages.
struct UnfoldVeil: UIViewRepresentable {
    let hinge: HingeBox
    var cover: () -> UIImage?
    /// The pages underneath are laid out and showing.
    var isReady: () -> Bool
    var onDone: () -> Void

    func makeUIView(context: Context) -> UnfoldVeilView { UnfoldVeilView(hinge: hinge) }

    func updateUIView(_ view: UnfoldVeilView, context: Context) {
        view.cover = cover
        view.isReady = isReady
        view.onDone = onDone
    }

    static func dismantleUIView(_ view: UnfoldVeilView, coordinator: ()) { view.reset() }
}

final class UnfoldVeilView: UIView {
    var cover: () -> UIImage? = { nil }
    var isReady: () -> Bool = { false }
    var onDone: () -> Void = {}

    private let hinge: HingeBox
    private let base = UIView()
    private let coverView = UIImageView()
    private let shade = CAGradientLayer()
    private var glass: UIVisualEffectView?
    private var glassAmount: UIViewPropertyAnimator?
    private var link: CADisplayLink?
    private var started = false
    private var progress: CGFloat = 0
    private var elapsed: Double = 0
    private var stillFor: Double = 0
    private var lastOpenness: Double = -1

    init(hinge: HingeBox) {
        self.hinge = hinge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        coverView.contentMode = .scaleToFill
        coverView.clipsToBounds = true
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 0.5)
        shade.colors = [0.96, 0.8, 0.45, 0.2].map { UIColor(red: 0.07, green: 0.05, blue: 0.035, alpha: $0).cgColor }
        shade.locations = [0, 0.4, 0.8, 1]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 50, !InnerScreen.isFolded(bounds.size) else {
            // Folded (or folded again before it finished): wait for the inner screen.
            if started { reset() }
            return
        }
        if !started { begin() }
        place()
    }

    private func begin() {
        started = true
        progress = 0
        elapsed = 0
        stillFor = 0
        lastOpenness = -1
        base.backgroundColor = ReaderStyle.load().theme.paper
        base.alpha = 1
        coverView.image = cover()
        coverView.backgroundColor = coverView.image == nil ? .black : .clear
        addSubview(base)
        addSubview(coverView)
        layer.addSublayer(shade)
        if !UIAccessibility.isReduceMotionEnabled {
            let glass = UIVisualEffectView(effect: nil)
            addSubview(glass)
            let amount = UIViewPropertyAnimator(duration: 1, curve: .linear) { glass.effect = UIBlurEffect(style: .regular) }
            amount.pausesOnCompletion = true
            amount.fractionComplete = 0
            self.glass = glass
            glassAmount = amount
        }
        show(0)
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        base.frame = b
        glass?.frame = b
        if b.width > b.height {
            let half = (b.width / 2).rounded(.down)
            coverView.frame = CGRect(x: half, y: 0, width: b.width - half, height: b.height)
            shade.frame = CGRect(x: 0, y: 0, width: half, height: b.height)
        } else {
            coverView.frame = b
            shade.frame = .zero
        }
        CATransaction.commit()
    }

    func reset() {
        link?.invalidate()
        link = nil
        glassAmount?.stopAnimation(true)
        glassAmount = nil
        glass?.removeFromSuperview()
        glass = nil
        base.removeFromSuperview()
        coverView.removeFromSuperview()
        coverView.image = nil
        shade.removeFromSuperlayer()
        started = false
    }

    @objc private func step(_ link: CADisplayLink) {
        // Never skip ahead after a slow frame: the picture only ever moves a little at a time.
        let dt = max(1.0 / 240, min(1.0 / 40, link.targetTimestamp - link.timestamp))
        elapsed += dt
        let ready = isReady()

        var target: CGFloat = 1
        if !hinge.full, let openness = hinge.openness {
            stillFor = abs(openness - lastOpenness) < 0.004 ? stillFor + dt : 0
            if stillFor == 0 { lastOpenness = openness }
            // Follows your hand. Held still partway, it finishes by itself.
            if stillFor < 0.35 { target = min(0.96, Self.ramp(0.45, 0.95, CGFloat(openness))) }
        }
        if ready {
            base.alpha = max(0, base.alpha - CGFloat(dt / 0.12))
        } else {
            target = min(target, 0.15)
        }

        let most = CGFloat(dt / 0.5)
        let move = (target - progress) * CGFloat(1 - exp(-dt * 13))
        progress += max(-most, min(most, move))
        if target == 1, progress > 0.994 { progress = 1 }
        show(progress)

        if (progress >= 1 && ready) || elapsed > 10 {
            link.invalidate()
            self.link = nil
            onDone()
        }
    }

    private func show(_ p: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        coverView.alpha = 1 - Self.ramp(0.15, 0.72, p)
        shade.opacity = Float(1 - Self.ramp(0, 0.9, p))
        CATransaction.commit()
        glassAmount?.fractionComplete = 0.5 * Self.ramp(0, 0.35, p) * (1 - Self.ramp(0.5, 1, p))
    }

    /// 0 below `a`, 1 above `b`, easing in between.
    private static func ramp(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = max(0, min(1, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
