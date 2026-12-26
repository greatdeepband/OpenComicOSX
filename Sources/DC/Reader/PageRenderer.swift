import Metal
import QuartzCore
import simd

/// Draws one frame of the reader. Knows nothing about comics: it is handed
/// rectangles and textures.
final class PageRenderer {
    // Must match the structs in Shaders.metal, field for field.
    struct PageUniforms {
        var rect: SIMD4<Float> = .zero
        var clip: SIMD4<Float> = .zero
        var black: SIMD3<Float> = .zero
        var opacity: Float = 1
        var white: SIMD3<Float> = .one
        var dim: Float = 0
        var spotlight: SIMD4<Float> = [0, 0, 1, 1]
        var viewport: SIMD2<Float> = .zero
        var cutout: Float = 0
        var fast: Float = 0
    }

    private struct RingUniforms {
        var circle: SIMD4<Float>
        var viewport: SIMD2<Float>
        var opacity: Float
        var ring: Float
    }

    struct Quad {
        var texture: MTLTexture
        var uniforms: PageUniforms
    }

    struct Loupe {
        var centre: SIMD2<Float>     // pixels
        var radius: Float
        var opacity: Float
        var quads: [Quad]
    }

    let queue: MTLCommandQueue
    private let page: MTLRenderPipelineState
    private let ring: MTLRenderPipelineState

    init?(device: MTLDevice) {
        guard let queue = device.makeCommandQueue(), let library = Self.library(device) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            let c = d.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            c.isBlendingEnabled = true                               // premultiplied alpha
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let page = pipeline("pageVertex", "pageFragment"), let ring = pipeline("ringVertex", "ringFragment") else { return nil }
        self.queue = queue; self.page = page; self.ring = ring
    }

    /// The app bundle ships the shader source; Swift package builds have a compiled library.
    private static func library(_ device: MTLDevice) -> MTLLibrary? {
        if let url = Bundle.main.url(forResource: "Shaders", withExtension: "metal"), let source = try? String(contentsOf: url, encoding: .utf8) {
            do { return try device.makeLibrary(source: source, options: nil) } catch { dcLog("shader compile failed: \(error)") }
        }
        return device.makeDefaultLibrary()
    }

    func encode(into target: MTLTexture, background: MTLClearColor, quads: [Quad], loupe: Loupe?, commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = background
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let viewport = SIMD2<Float>(Float(target.width), Float(target.height))

        func draw(_ quads: [Quad]) {
            encoder.setRenderPipelineState(page)
            for quad in quads {
                var u = quad.uniforms
                u.viewport = viewport
                encoder.setVertexBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&u, length: MemoryLayout<PageUniforms>.stride, index: 0)
                encoder.setFragmentTexture(quad.texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        draw(quads)
        if let loupe {
            func circle(ring isRing: Bool) {
                var u = RingUniforms(circle: [loupe.centre.x, loupe.centre.y, loupe.radius, 5], viewport: viewport,
                                     opacity: loupe.opacity, ring: isRing ? 1 : 0)
                encoder.setRenderPipelineState(ring)
                encoder.setVertexBytes(&u, length: MemoryLayout<RingUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&u, length: MemoryLayout<RingUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            circle(ring: false)
            draw(loupe.quads)
            circle(ring: true)
        }
        encoder.endEncoding()
    }
}
