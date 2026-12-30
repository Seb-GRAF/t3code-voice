import MetalKit
import os

/// Draws the orb: see Orb.metal and Glass.metal, and `CharacterRenderer`.
enum OrbRenderer {
    static let device = MTLCreateSystemDefaultDevice()!
    static let queue = device.makeCommandQueue()!
    static let library = device.makeDefaultLibrary()!
    private typealias Pipelines = [String: MTLRenderPipelineState]
    private static let built = OSAllocatedUnfairLock<[OrbMatter: Pipelines]>(uncheckedState: [:])
    private static let building = OSAllocatedUnfairLock<Set<OrbMatter>>(initialState: [])

    /// The fragment functions of each matter, with their vertex function.
    private static func functions(of matter: OrbMatter) -> [String: String] {
        switch matter {
        case .silk: ["orbLight": "orbCorner", "orbThreadSilk": "orbThread", "orbBall": "orbCorner", "orbKnotSilk": "orbKnot"]
        case .glass: ["orbGlass": "orbGlassCorner"]
        case .character: [:]
        }
    }

    /// Asks for it the first time. After an install, the GPU takes a while to build it.
    static func isReady(_ matter: OrbMatter) -> Bool {
        if built.withLockUnchecked({ $0[matter] != nil }) { return true }
        if building.withLock({ $0.insert(matter).inserted }) {
            DispatchQueue.global(qos: .userInitiated).async {
                let pipelines = Dictionary(uniqueKeysWithValues: functions(of: matter).map { ($0, pipeline($1, $0)) })
                if matter == .character { CharacterRenderer.prepare() }
                built.withLockUnchecked { $0[matter] = pipelines }
            }
        }
        return false
    }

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

    static func draw(_ motion: OrbMotion, as matter: OrbMatter, in drawable: CAMetalDrawable) {
        if matter == .character { return CharacterRenderer.draw(motion, in: drawable) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let pipelines = built.withLockUnchecked { $0[matter]! }
        var uniforms = motion.uniforms
        var skeins = motion.skeins
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)

        func drawSquare(_ pipeline: String, reach: Float) {
            var reach = reach
            encoder.setRenderPipelineState(pipelines[pipeline]!)
            encoder.setVertexBytes(&reach, length: MemoryLayout<Float>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        func drawThreads(side: Float) {
            var side = side
            encoder.setRenderPipelineState(pipelines["orbThreadSilk"]!)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&side, length: MemoryLayout<Float>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 144, instanceCount: 98)
        }
        func drawSilk() {
            drawSquare("orbLight", reach: Float(OrbView.margin))
            if motion.hasFreeThreads { drawThreads(side: -1) }
            encoder.setFragmentBytes(&skeins, length: MemoryLayout<OrbSkein>.stride * skeins.count, index: 1)
            drawSquare("orbBall", reach: 1.6)
            if motion.hasFreeThreads { drawThreads(side: 1) }
            if !motion.knots.isEmpty {
                let knots = motion.knots.map { OrbKnot($0, light: motion.uniforms.time * 0.34) }
                encoder.setRenderPipelineState(pipelines["orbKnotSilk"]!)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
                encoder.setVertexBytes(knots, length: MemoryLayout<OrbKnot>.stride * knots.count, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 256, instanceCount: knots.count * 2)
            }
        }
        func drawGlass() {
            let drops = motion.drops
            var count = Int32(drops.count)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&skeins, length: MemoryLayout<OrbSkein>.stride * skeins.count, index: 1)
            encoder.setFragmentBytes(drops, length: MemoryLayout<OrbDrop>.stride * drops.count, index: 2)
            encoder.setFragmentBytes(&count, length: MemoryLayout<Int32>.stride, index: 3)
            drawSquare("orbGlass", reach: Float(OrbView.margin))
        }
        switch matter {
        case .silk: drawSilk()
        case .glass: drawGlass()
        case .character: break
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
    let sway: SIMD2<Float>

    init(_ knot: OrbMotion.Knot, light: Float) {
        let loop = KnotLoop(id: knot.id)
        (place, size, angle) = (knot.place, knot.size, knot.angle)
        (slow, fast, depth, lean) = (Float(loop.slow), Float(loop.fast), Float(loop.depth), Float(loop.lean))
        (height, waits, grown) = (Float(loop.height), knot.warmth, min(1, max(0, knot.reach)))
        sway = knot.sway
        // The lights of two knots do not run together.
        self.light = light + Float(loop.lean)
    }
}
