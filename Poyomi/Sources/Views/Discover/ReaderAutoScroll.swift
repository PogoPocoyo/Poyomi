import Foundation
import SwiftUI
import UIKit

/// Offset calculation shared by the display-link driver and the reader tests.
enum ReaderAutoScrollStep {
    static func next(offset: CGFloat, maximum: CGFloat, speed: Double, elapsed: TimeInterval) -> CGFloat {
        guard speed.isFinite, speed > 0, elapsed.isFinite, elapsed > 0, offset < maximum else { return offset }
        // A dropped frame should not jump the reader forward after a stall.
        return min(maximum, offset + CGFloat(speed * min(elapsed, 0.05)))
    }
}

@MainActor
final class ReaderAutoScroll: NSObject {
    private weak var scrollView: UIScrollView?
    private weak var source: UIView?
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var preciseOffset: CGFloat?
    private var lastAppliedOffset: CGFloat?
    private var finish: ((Bool) -> Void)?
    var speed = 60.0

    func attach(_ scrollView: UIScrollView, from source: UIView) {
        if self.scrollView === scrollView {
            self.source = source
            return
        }
        self.scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        self.scrollView = scrollView
        self.source = source
        lastTimestamp = nil
        preciseOffset = nil
        lastAppliedOffset = nil
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
    }

    func detach(from source: UIView) {
        guard self.source === source else { return }
        stop()
        scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        scrollView = nil
        self.source = nil
    }

    @discardableResult
    func start(speed: Double, onFinish: @escaping (Bool) -> Void) -> Bool {
        stop()
        guard let scrollView, scrollView.window != nil,
              !scrollView.isDragging, !scrollView.isTracking else { return false }

        self.speed = speed
        finish = onFinish
        // Invalidate any momentum from a flick just before Play.
        if scrollView.isDecelerating { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
        let target = DisplayLinkTarget(owner: self)
        let link = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.update(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        return true
    }

    func stop() {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        preciseOffset = nil
        lastAppliedOffset = nil
        finish = nil
    }

    private func complete(reachedEnd: Bool) {
        let callback = finish
        stop()
        callback?(reachedEnd)
    }

    @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { complete(reachedEnd: false) }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let scrollView, scrollView.window != nil else { complete(reachedEnd: false); return }
        guard !scrollView.isDragging else { complete(reachedEnd: false); return }
        // A tap is handled by the reader (pause + show controls). Don't consume it
        // as a drag, or a tap zone could turn it into a page jump instead.
        if scrollView.isTracking { lastTimestamp = nil; return }
        let previous = lastTimestamp
        lastTimestamp = link.timestamp
        guard let previous else { return }

        let current = scrollView.contentOffset
        let insets = scrollView.adjustedContentInset
        let maximum = max(-insets.top, scrollView.contentSize.height - scrollView.bounds.height + insets.bottom)
        guard maximum.isFinite, current.y.isFinite else { complete(reachedEnd: false); return }
        let base = lastAppliedOffset == current.y ? preciseOffset ?? current.y : current.y
        let next = ReaderAutoScrollStep.next(offset: base, maximum: maximum, speed: speed, elapsed: link.timestamp - previous)
        if next > current.y {
            scrollView.setContentOffset(CGPoint(x: current.x, y: next), animated: false)
        }
        preciseOffset = next
        lastAppliedOffset = scrollView.contentOffset.y
        if next >= maximum { complete(reachedEnd: true) }
    }
}

/// A weak relay avoids a display link retaining a reader after it disappears.
@MainActor
private final class DisplayLinkTarget: NSObject {
    weak var owner: ReaderAutoScroll?

    init(owner: ReaderAutoScroll) { self.owner = owner }

    @objc func update(_ link: CADisplayLink) {
        if let owner { owner.tick(link) } else { link.invalidate() }
    }
}

/// Resolves just the scroll view containing this Webtoon reader. It doesn't change its delegate or gestures.
struct ReaderAutoScrollProbe: UIViewRepresentable {
    let driver: ReaderAutoScroll

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.driver = driver
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.connect() }

    static func dismantleUIView(_ view: Probe, coordinator: ()) {
        view.driver?.detach(from: view)
    }

    final class Probe: UIView {
        weak var driver: ReaderAutoScroll?

        override func didMoveToSuperview() { super.didMoveToSuperview(); connect() }
        override func didMoveToWindow() { super.didMoveToWindow(); connect() }
        override func layoutSubviews() { super.layoutSubviews(); connect() }

        func connect() {
            guard window != nil else { driver?.detach(from: self); return }
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    driver?.attach(scrollView, from: self)
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
