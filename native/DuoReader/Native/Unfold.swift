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

/// Only for a book that isn't ready the moment you unfold: its cover waits on the right half until
/// the pages are laid out, then clears. Usually the pages are ready and this shows nothing.
struct UnfoldVeil: UIViewRepresentable {
    var cover: () -> UIImage?
    var isReady: () -> Bool
    var onDone: () -> Void

    func makeUIView(context: Context) -> UnfoldVeilView { UnfoldVeilView() }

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

    private let base = UIView()
    private let coverView = UIImageView()
    private var link: CADisplayLink?
    private var started = false
    private var elapsed: Double = 0

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        base.backgroundColor = .black
        coverView.contentMode = .scaleToFill
        base.addSubview(coverView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 50, !InnerScreen.isFolded(bounds.size) else {
            if started { reset() }       // folded, or folded again before it finished
            return
        }
        if !started {
            started = true
            elapsed = 0
            if isReady() {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.started else { return }
                    self.onDone()
                }
                return
            }
            coverView.image = cover()
            base.alpha = 1
            addSubview(base)
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        base.frame = bounds
        let half = (bounds.width / 2).rounded(.down)
        coverView.frame = bounds.width > bounds.height
            ? CGRect(x: half, y: 0, width: bounds.width - half, height: bounds.height) : bounds
    }

    func reset() {
        link?.invalidate()
        link = nil
        base.removeFromSuperview()
        coverView.image = nil
        started = false
    }

    @objc private func step(_ link: CADisplayLink) {
        elapsed += max(1.0 / 240, min(1.0 / 30, link.targetTimestamp - link.timestamp))
        guard isReady() || elapsed > 10 else { return }
        link.invalidate()
        self.link = nil
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
            self.base.alpha = 0
        } completion: { [weak self] _ in
            guard let self, self.started else { return }
            self.onDone()
        }
    }
}
