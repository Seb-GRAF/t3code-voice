import MetalKit

/// Draws the five layers of the orb: see Orb.metal.
@MainActor
enum OrbRenderer {
    static let device = MTLCreateSystemDefaultDevice()!
    private static let queue = device.makeCommandQueue()!
    private static let library = device.makeDefaultLibrary()!
    private static let light = pipeline("orbCorner", "orbLight")
    private static let threads = pipeline("orbThread", "orbThreadSilk")
    private static let ball = pipeline("orbCorner", "orbBall")
    private static let knots = pipeline("orbKnot", "orbKnotSilk")
    private static let glass = pipeline("orbCorner", "orbGlass")
    nonisolated(unsafe) static var study = Int32(ProcessInfo.processInfo.environment["STUDY"] ?? "-1")!

    private static func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try! device.makeRenderPipelineState(descriptor: descriptor)
    }

    static func draw(_ motion: OrbMotion, in drawable: CAMetalDrawable) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = motion.uniforms
        var skeins = motion.skeins
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)

        func drawSquare(_ state: MTLRenderPipelineState, reach: Float) {
            var reach = reach
            encoder.setRenderPipelineState(state)
            encoder.setVertexBytes(&reach, length: MemoryLayout<Float>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        func drawThreads(side: Float) {
            var side = side
            encoder.setRenderPipelineState(threads)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&side, length: MemoryLayout<Float>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 144, instanceCount: 98)
        }
        if study >= 0 {
            var knots = motion.knots.map { OrbKnot($0, light: motion.uniforms.time * 0.34) }, count = Int32(knots.count), which = study
            if knots.isEmpty { knots = [OrbKnot(.init(id: "", waits: false, slot: 0, orbit: Spring(), warmth: 0), light: 0)] }
            encoder.setFragmentBytes(&skeins, length: MemoryLayout<OrbSkein>.stride * skeins.count, index: 1)
            encoder.setFragmentBytes(&knots, length: MemoryLayout<OrbKnot>.stride * knots.count, index: 2)
            encoder.setFragmentBytes(&count, length: 4, index: 3)
            encoder.setFragmentBytes(&which, length: 4, index: 4)
            drawSquare(glass, reach: Float(OrbView.margin))
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
            return
        }
        drawSquare(light, reach: Float(OrbView.margin))
        if motion.hasFreeThreads { drawThreads(side: -1) }
        encoder.setFragmentBytes(&skeins, length: MemoryLayout<OrbSkein>.stride * skeins.count, index: 1)
        drawSquare(ball, reach: 1.6)
        if motion.hasFreeThreads { drawThreads(side: 1) }
        if !motion.knots.isEmpty {
            let knots = motion.knots.map { OrbKnot($0, light: motion.uniforms.time * 0.34) }
            encoder.setRenderPipelineState(Self.knots)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
            encoder.setVertexBytes(knots, length: MemoryLayout<OrbKnot>.stride * knots.count, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 256, instanceCount: knots.count * 2)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }
}

/// One thread of T3 around the ball: `Knot` in Orb.metal.
private struct OrbKnot {
    let place: SIMD2<Float>
    let size, angle: Float
    let slow, fast, depth, lean: Float
    let height, waits, grown, light: Float

    init(_ knot: OrbMotion.Knot, light: Float) {
        let loop = KnotLoop(id: knot.id)
        (place, size, angle) = (knot.place, knot.size, knot.angle)
        (slow, fast, depth, lean) = (Float(loop.slow), Float(loop.fast), Float(loop.depth), Float(loop.lean))
        (height, waits, grown) = (Float(loop.height), knot.warmth, min(1, max(0, knot.reach)))
        // The lights of two knots do not run together.
        self.light = light + Float(loop.lean)
    }
}
