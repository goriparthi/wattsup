import AppKit
import SwiftUI

extension EnvironmentValues {
    /// False while the window is minimized, covered or on another Space, so animations can stop.
    @Entry var windowIsOnScreen = true
}

extension View {
    /// Publishes whether the hosting window is actually visible to the views inside it.
    func tracksWindowVisibility() -> some View { modifier(WindowVisibilityModifier()) }
}

private struct WindowVisibilityModifier: ViewModifier {
    @State private var onScreen = true

    func body(content: Content) -> some View {
        content
            .environment(\.windowIsOnScreen, onScreen)
            .background(Probe(onScreen: $onScreen))
    }

    private struct Probe: NSViewRepresentable {
        @Binding var onScreen: Bool

        func makeNSView(context: Context) -> ProbeView { ProbeView(onChange: { onScreen = $0 }) }
        func updateNSView(_ view: ProbeView, context: Context) { view.onChange = { onScreen = $0 } }
    }

    final class ProbeView: NSView {
        var onChange: (Bool) -> Void
        private var observer: NSObjectProtocol?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            let visible = window?.occlusionState.contains(.visible) ?? false
            onChange(visible)
        }
    }
}
