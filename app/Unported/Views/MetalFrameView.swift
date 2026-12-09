// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import AppKit
import Metal
import QuartzCore

/// Displays a Metal texture (the frame a HW-render libretro core produced in
/// Vulkan, exported to an MTLTexture by the bridge) in a CAMetalLayer, drawn with
/// a fullscreen textured triangle. Stage-5 display path.
///
/// NOTE: compiles and is self-contained, but the end-to-end path (a real Vulkan
/// core → exported texture → here) is unverified — no HW core is enabled yet.
struct MetalFrameView: NSViewRepresentable {
    /// id<MTLTexture> from unported_vk_current_metal_texture, or nil.
    let texture: UnsafeMutableRawPointer?

    func makeNSView(context: Context) -> MetalNSView { MetalNSView() }
    func updateNSView(_ nsView: MetalNSView, context: Context) {
        nsView.present(rawTexture: texture)
    }
}

final class MetalNSView: NSView {
    private let device = MTLCreateSystemDefaultDevice()
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var metalLayer: CAMetalLayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setup()
    }
    required init?(coder: NSCoder) { super.init(coder: coder); wantsLayer = true; setup() }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        metalLayer = layer
        return layer
    }

    private func setup() {
        guard let device else { return }
        queue = device.makeCommandQueue()
        // Fullscreen triangle that samples the source texture (v flipped: Metal
        // textures are top-left origin, NDC is bottom-left).
        let src = """
        #include <metal_stdlib>
        using namespace metal;
        struct VOut { float4 pos [[position]]; float2 uv; };
        vertex VOut vmain(uint vid [[vertex_id]]) {
            float2 p[3]  = { float2(-1,-1), float2(3,-1), float2(-1,3) };
            float2 uv[3] = { float2(0,1),  float2(2,1),  float2(0,-1) };
            VOut o; o.pos = float4(p[vid], 0, 1); o.uv = uv[vid]; return o;
        }
        fragment float4 fmain(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(filter::nearest);
            return tex.sample(s, in.uv);
        }
        """
        guard let lib = try? device.makeLibrary(source: src, options: nil) else { return }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "vmain")
        desc.fragmentFunction = lib.makeFunction(name: "fmain")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try? device.makeRenderPipelineState(descriptor: desc)
    }

    /// Convert the raw id<MTLTexture> to a Swift MTLTexture and draw it.
    func present(rawTexture: UnsafeMutableRawPointer?) {
        guard let rawTexture,
              let tex = Unmanaged<AnyObject>.fromOpaque(rawTexture).takeUnretainedValue() as? MTLTexture
        else { return }
        draw(texture: tex)
    }

    private func draw(texture: MTLTexture) {
        guard let metalLayer, let queue, let pipeline else { return }
        metalLayer.drawableSize = bounds.size.width > 0
            ? CGSize(width: bounds.width * (window?.backingScaleFactor ?? 2),
                     height: bounds.height * (window?.backingScaleFactor ?? 2))
            : CGSize(width: texture.width, height: texture.height)
        guard let drawable = metalLayer.nextDrawable(),
              let cmd = queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentTexture(texture, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}
