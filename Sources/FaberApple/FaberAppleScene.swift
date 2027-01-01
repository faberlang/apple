#if os(iOS)
import SwiftUI
import UIKit

private struct FaberAppleSceneIDKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

public extension EnvironmentValues {
    /// The attached window scene's persistent identifier, or nil until attached.
    var faberAppleSceneID: String? {
        get { self[FaberAppleSceneIDKey.self] }
        set { self[FaberAppleSceneIDKey.self] = newValue }
    }
}

public extension View {
    /// Installs scene-scoped presentation and inbound URL hooks on an iOS root view.
    func faberAppleScene() -> some View {
        modifier(FaberAppleSceneModifier())
    }
}

@MainActor
private final class SceneIDState: ObservableObject {
    @Published var sceneID: String?
    private var revision = 0

    func set(_ value: String?) {
        revision += 1
        let current = revision
        // UIKit may report attachment while SwiftUI is updating its view tree.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.revision == current else { return }
            self.sceneID = value
        }
    }
}

private struct FaberAppleSceneModifier: ViewModifier {
    @StateObject private var state = SceneIDState()

    func body(content: Content) -> some View {
        content
            .environment(\.faberAppleSceneID, state.sceneID)
            .background(SceneWindowReader(state: state).frame(width: 0, height: 0))
            .onOpenURL { FaberAppleURL.reportInboundURL($0, source: .openURL) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) {
                FaberAppleURL.reportUserActivity($0)
            }
    }
}

/// Manages exactly one registration; old readers can only remove their own token.
@MainActor
final class FaberAppleSceneAnchor {
    private var token: FaberApplePresentationToken?
    private weak var registeredWindow: UIWindow?
    private let changed: (String?) -> Void

    init(changed: @escaping (String?) -> Void) { self.changed = changed }

    func update(window: UIWindow?) {
        update(window: window, sceneID: window?.windowScene?.session.persistentIdentifier)
    }

    // The explicit identity overload also permits exercising replacement and teardown
    // without manufacturing a UIKit-owned UIWindowScene in unit tests.
    func update(window: UIWindow?, sceneID: String?) {
        guard let window, let sceneID, !sceneID.isEmpty else {
            clear()
            return
        }
        if token?.sceneID == sceneID, registeredWindow === window { return }
        clear()
        token = FaberApplePresentation.register(sceneID: sceneID, window: window)
        registeredWindow = token == nil ? nil : window
        if token != nil { changed(sceneID) }
    }

    func clear() {
        guard let token else { return }
        FaberApplePresentation.unregister(token: token)
        self.token = nil
        registeredWindow = nil
        changed(nil)
    }
}

private struct SceneWindowReader: UIViewRepresentable {
    let state: SceneIDState

    func makeCoordinator() -> FaberAppleSceneAnchor {
        FaberAppleSceneAnchor { [weak state] in state?.set($0) }
    }

    func makeUIView(context: Context) -> SceneWindowView {
        let view = SceneWindowView()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [weak coordinator = context.coordinator] in coordinator?.update(window: $0) }
        return view
    }

    func updateUIView(_ view: SceneWindowView, context: Context) {
        context.coordinator.update(window: view.window)
    }

    static func dismantleUIView(_ view: SceneWindowView, coordinator: FaberAppleSceneAnchor) {
        view.onWindowChange = nil
        coordinator.clear()
    }
}

private final class SceneWindowView: UIView {
    var onWindowChange: ((UIWindow?) -> Void)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
}
#endif
