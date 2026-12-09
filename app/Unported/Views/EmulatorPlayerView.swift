// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit

/// Window content for a running emulator: the canvas (the core's framebuffer
/// blown up to fit the window) plus a small overlay shown while the core is
/// loading or has failed. Lives in its own `WindowGroup` so each game gets a
/// separate window the user can resize independently of Unported's main window.
struct EmulatorPlayerView: View {
    /// The view owns the runner: it starts when the window appears and stops
    /// when it disappears, so closing the window cleans up the core.
    @State private var runner: EmulatorRunner
    /// Library id of the game being played, so this window can report it as running
    /// (tile badge + "En cours" section). nil when opened outside the library.
    var appID: UUID?
    @Environment(AppLibrary.self) private var library

    init(rom: URL, core: LibretroCoreSpec, appID: UUID? = nil) {
        self.appID = appID
        _runner = State(initialValue: EmulatorRunner(rom: rom, core: core))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if runner.isHardwareRendered {
                    // GPU-rendered cores (N64/PS1 3D via Vulkan→Metal) display here.
                    MetalFrameView(texture: runner.currentMetalTexture)
                } else {
                    EmulatorCanvas(image: runner.currentFrame,
                                   nativeSize: runner.nativeSize,
                                   onPointer: { runner.handlePointer(normalized: $0, pressed: $1) },
                                   onKeyDown: { runner.handleKey(event: $0, pressed: true) },
                                   onKeyUp: { runner.handleKey(event: $0, pressed: false) })
                }
            }
            .onKeyDownUp(
                down: { runner.handleKey(event: $0, pressed: true) },
                up:   { runner.handleKey(event: $0, pressed: false) })
            overlay
            statusToast
        }
        .navigationTitle(runner.title)
        .task { await runner.start() }
        .onAppear { if let appID { library.running.insert(appID) } }
        .onDisappear {
            if let appID { library.running.remove(appID) }
            runner.stop()
        }
    }

    /// Brief centered toast for save/load-state feedback ("État sauvegardé"…).
    @ViewBuilder
    private var statusToast: some View {
        if let message = runner.statusMessage {
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.7), in: Capsule())
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch runner.state {
        case .loading:
            // Reflect what the core manager is doing — usually a one-time
            // download on first launch, ~2 MB per core.
            let mgr = EmulatorCoreManager.shared
            VStack(spacing: 12) {
                switch mgr.phase {
                case .downloading(let p):
                    ProgressView(value: p)
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                    Text(String(format: "Téléchargement du core… %d %%", Int(p * 100)))
                        .foregroundStyle(.white)
                case .extracting:
                    ProgressView()
                    Text("Extraction…").foregroundStyle(.white)
                default:
                    ProgressView()
                    Text("Préparation…").foregroundStyle(.white)
                }
            }
            .padding(20)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        case .failed(let m):
            VStack(spacing: 8) {
                Text("Échec").font(.headline).foregroundStyle(.white)
                Text(m).font(.callout).foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: 360)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
        default:
            EmptyView()
        }
    }
}

// MARK: - Canvas (NSView with a CALayer fed every frame)

/// A nearest-neighbour scaled bitmap view. We use a CALayer because it lets us
/// swap the displayed image (`contents = CGImage`) at 60 Hz without going
/// through SwiftUI's diffing on every frame.
private struct EmulatorCanvas: NSViewRepresentable {
    let image: CGImage?
    let nativeSize: CGSize
    /// Touch forwarding: normalized point (0…1, top-left origin) + pressed flag.
    var onPointer: ((CGPoint, Bool) -> Void)? = nil
    /// Key forwarding. A click on the canvas makes it the first responder (it
    /// accepts, for DS touch), after which the `KeyEventCapture` view behind it no
    /// longer receives keys — so the canvas has to forward them as well.
    var onKeyDown: ((NSEvent) -> Void)? = nil
    var onKeyUp: ((NSEvent) -> Void)? = nil

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.black.cgColor
        v.layer?.magnificationFilter = .nearest
        v.layer?.minificationFilter = .nearest
        v.onPointer = onPointer
        v.onKeyDown = onKeyDown
        v.onKeyUp = onKeyUp
        return v
    }

    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        if let image {
            // CALayer's `contents = CGImage` is the cheapest way to push a new
            // framebuffer — Core Animation uploads it to the GPU once and reuses
            // the texture until we replace it next frame.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            nsView.layer?.contents = image
            CATransaction.commit()
        }
        nsView.aspectRatio = nativeSize
        nsView.onPointer = onPointer
        nsView.onKeyDown = onKeyDown
        nsView.onKeyUp = onKeyUp
    }
}

/// NSView with a single role: forward key events to a closure, and letter-box
/// its CALayer to the core's native aspect ratio (so a GBA's 3:2 doesn't get
/// stretched into a 16:9 window).
final class CanvasNSView: NSView {
    var onKeyDown: ((NSEvent) -> Void)?
    var onKeyUp: ((NSEvent) -> Void)?
    /// Touch forwarding: normalized point (0…1, top-left origin) + pressed flag.
    var onPointer: ((CGPoint, Bool) -> Void)?
    var aspectRatio: CGSize = .zero { didSet { needsLayout = true } }

    /// The letter-boxed image rect in view coordinates (set in layout()), used to
    /// map mouse clicks back to framebuffer-relative touch coordinates.
    private var fittedRect: CGRect = .zero

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if event.isARepeat { return }   // libretro joypad is a held-state bitset
        onKeyDown?(event)
    }
    override func keyUp(with event: NSEvent) { onKeyUp?(event) }

    // Mouse → touch pointer (DS bottom screen). We map within the displayed image
    // rect and flip Y so (0,0) is the top-left of the framebuffer, as libretro expects.
    override func mouseDown(with event: NSEvent)    { forwardPointer(event, pressed: true) }
    override func mouseDragged(with event: NSEvent) { forwardPointer(event, pressed: true) }
    override func mouseUp(with event: NSEvent)      { forwardPointer(event, pressed: false) }

    private func forwardPointer(_ event: NSEvent, pressed: Bool) {
        guard let onPointer, fittedRect.width > 0, fittedRect.height > 0 else { return }
        let loc = convert(event.locationInWindow, from: nil)   // view coords, bottom-left origin
        let nx = (loc.x - fittedRect.minX) / fittedRect.width
        let nyFromBottom = (loc.y - fittedRect.minY) / fittedRect.height
        onPointer(CGPoint(x: nx, y: 1 - nyFromBottom), pressed)
    }

    override func layout() {
        super.layout()
        guard aspectRatio.width > 0, aspectRatio.height > 0, let layer else { return }
        let bounds = self.bounds
        let coreAR = aspectRatio.width / aspectRatio.height
        let viewAR = bounds.width / max(bounds.height, 1)
        let fitted: CGRect
        if viewAR > coreAR {
            let w = bounds.height * coreAR
            fitted = CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: bounds.height)
        } else {
            let h = bounds.width / coreAR
            fitted = CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        }
        layer.frame = fitted
        fittedRect = fitted
    }
}

// MARK: - Key-event bridge for SwiftUI

private struct KeyEventModifier: ViewModifier {
    let down: (NSEvent) -> Void
    let up: (NSEvent) -> Void

    func body(content: Content) -> some View {
        content.background(KeyEventCapture(down: down, up: up))
    }
}

private struct KeyEventCapture: NSViewRepresentable {
    let down: (NSEvent) -> Void
    let up: (NSEvent) -> Void

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        v.onKeyDown = down
        v.onKeyUp = up
        return v
    }
    func updateNSView(_ nsView: CanvasNSView, context: Context) {
        nsView.onKeyDown = down
        nsView.onKeyUp = up
    }
}

private extension View {
    func onKeyDownUp(down: @escaping (NSEvent) -> Void,
                     up: @escaping (NSEvent) -> Void) -> some View {
        modifier(KeyEventModifier(down: down, up: up))
    }
}
