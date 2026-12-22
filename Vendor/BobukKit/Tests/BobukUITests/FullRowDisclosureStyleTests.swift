import AppKit
import SwiftUI
import Testing
@testable import BobukUI

@MainActor @Suite(.serialized) struct FullRowDisclosureStyleTests {
    @Observable final class Model {
        var isExpanded = false
        var reduceMotion = false
        /// The animation of every change of `isExpanded` that reached the mounted view, in order.
        @ObservationIgnored var animations: [Animation?] = []
    }

    private struct Sample: View {
        @Bindable var model: Model
        var body: some View {
            DisclosureGroup("More colors", isExpanded: $model.isExpanded) {
                Color.clear.frame(height: 40)
            }
            .disclosureGroupStyle(.fullRow)
            .frame(width: 300)
            .frame(height: 100, alignment: .top)
        }
    }

    /// The same group with a Reduce Motion value of its own; it records the animation of each toggle.
    private struct MotionSample: View {
        @Bindable var model: Model
        var body: some View {
            DisclosureGroup("More colors", isExpanded: $model.isExpanded) {
                Color.clear.frame(height: 40)
            }
            .disclosureGroupStyle(.fullRow)
            .frame(width: 300)
            .frame(height: 100, alignment: .top)
            .background(AnimationProbe(isExpanded: model.isExpanded) { model.animations.append($0) })
            .environment(\._accessibilityReduceMotion, model.reduceMotion)
        }
    }

    /// Reports the animation of the transaction that changed `isExpanded`.
    private struct AnimationProbe: NSViewRepresentable {
        final class Coordinator { var isExpanded = false }
        let isExpanded: Bool
        let onToggle: (Animation?) -> Void

        func makeCoordinator() -> Coordinator { Coordinator() }
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) {
            guard context.coordinator.isExpanded != isExpanded else { return }
            context.coordinator.isExpanded = isExpanded
            onToggle(context.transaction.animation)
        }
    }

    /// The chevron, the title and the empty end of the row all open and close the group; a click on
    /// the content does neither.
    @Test func everyPointOfTheHeaderRowTogglesTheGroup() {
        let model = Model()
        let (window, host) = mount(Sample(model: model))
        defer { window.close() }

        for x in [5.0, 50, 290] {
            click(window, at: CGPoint(x: x, y: 93))
            #expect(model.isExpanded, "a click at x=\(x) opens the group")
            host.layoutSubtreeIfNeeded()
            click(window, at: CGPoint(x: x, y: 60))
            #expect(model.isExpanded, "a click on the content keeps the group open")
            click(window, at: CGPoint(x: x, y: 93))
            #expect(!model.isExpanded, "a second click at x=\(x) closes the group")
            host.layoutSubtreeIfNeeded()
        }
        #expect(!window.isKeyWindow)
    }

    /// Reduce Motion drops the animation in both directions, also when it changes in a mounted group.
    @Test func reduceMotionTogglesWithoutAnimation() {
        let model = Model()
        let (window, host) = mount(MotionSample(model: model))
        defer { window.close() }
        let animated = Animation.easeInOut(duration: 0.15)

        for (reduceMotion, expected) in [(false, animated), (true, nil), (false, animated)] as [(Bool, Animation?)] {
            model.reduceMotion = reduceMotion
            settle(host)
            model.animations = []
            click(window, at: CGPoint(x: 290, y: 93))
            #expect(model.isExpanded)
            settle(host)
            click(window, at: CGPoint(x: 290, y: 93))
            #expect(!model.isExpanded)
            settle(host)
            #expect(model.animations == [expected, expected], "Reduce Motion \(reduceMotion): expansion, collapse")
        }
        #expect(!window.isKeyWindow)
    }

    /// Events reach only ordered-in windows; this one is outside every display and never key.
    private func mount(_ view: some View) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 300, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = ChromeWindow.hosting(view)
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    /// Lets SwiftUI take a model or environment change before the next click.
    private func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
    }

    private func click(_ window: NSWindow, at point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            window.sendEvent(event)
        }
    }
}
