import MetalKit

/// Draws the orb as a character: see Character.metal.
enum CharacterRenderer {
    private static let device = OrbRenderer.device
    private static let library = OrbRenderer.library

    /// `cells` in Character.metal, on each side of each of the six faces.
    private static let cells = 24
    private static let points = 6 * (cells + 1) * (cells + 1)
    /// How many times the mesh is drawn, from the skin to the tips of the wool.
    private static let layers = 5

    /// Whatever takes a while, the first time.
    private struct Made {
        let ground = pipeline("orbCorner", "characterGround")
        let tie = pipeline("characterTie", "characterTieColour")
        let ball = pipeline("characterBall", "characterBallColour")
        let eye = pipeline("characterEye", "characterEyeColour")
        let wool = pipeline("characterWool", "characterWoolColour")
        let shape = kernel("characterShape")
        /// The skin hides what is behind it, and the wool does not hide the wool.
        let solid = depth(writes: true), soft = depth(writes: false), above = depth(.always, writes: false)
        let points = device.makeBuffer(length: CharacterRenderer.points * 32, options: .storageModePrivate)!
        let fleeces = device.makeBuffer(length: CharacterRenderer.points * 96, options: .storageModePrivate)!
        let corners = CharacterRenderer.corners()
        let fibres = texture(.type3D, side: 128, depth: 128), turns = texture(.typeCube, side: 512, depth: 1)
    }

    private static func kernel(_ name: String) -> MTLComputePipelineState {
        try! device.makeComputePipelineState(function: library.makeFunction(name: name)!)
    }

    private static func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try! device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func depth(_ compare: MTLCompareFunction = .lessEqual, writes: Bool) -> MTLDepthStencilState {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = compare
        descriptor.isDepthWriteEnabled = writes
        return device.makeDepthStencilState(descriptor: descriptor)!
    }

    private static func texture(_ type: MTLTextureType, side: Int, depth: Int) -> MTLTexture {
        let descriptor = MTLTextureDescriptor()
        (descriptor.textureType, descriptor.pixelFormat) = (type, .rgba8Unorm)
        (descriptor.width, descriptor.height, descriptor.depth) = (side, side, depth)
        descriptor.mipmapLevelCount = 6
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return device.makeTexture(descriptor: descriptor)!
    }

    /// The triangles between the points.
    private static func corners() -> MTLBuffer {
        let row = UInt16(cells + 1)
        var corners: [UInt16] = []
        for face in 0..<UInt16(6) {
            for y in 0..<UInt16(cells) {
                for x in 0..<UInt16(cells) {
                    let first = (face * row + y) * row + x
                    corners += [first, first + 1, first + row, first + 1, first + row + 1, first + row]
                }
            }
        }
        return device.makeBuffer(bytes: corners, length: corners.count * 2)!
    }

    private static let made: Made = {
        let made = Made(), commands = OrbRenderer.queue.makeCommandBuffer()!, compute = commands.makeComputeCommandEncoder()!
        func run(_ name: String, _ size: MTLSize) {
            compute.setComputePipelineState(kernel(name))
            compute.dispatchThreads(size, threadsPerThreadgroup: MTLSize(width: 8, height: min(8, size.height), depth: 1))
        }
        compute.setTexture(made.fibres, index: 0)
        run("characterFibres", MTLSize(width: 128, height: 128, depth: 128))
        compute.setTexture(made.turns, index: 0)
        run("characterWound", MTLSize(width: 512, height: 512, depth: 6))
        compute.setBuffer(made.points, offset: 0, index: 0)
        run("characterPoints", MTLSize(width: points, height: 1, depth: 1))
        compute.endEncoding()
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: made.fibres)
        blit.generateMipmaps(for: made.turns)
        blit.endEncoding()
        commands.commit()
        return made
    }()

    static func prepare() { _ = made }

    /// Only on the thread of the orbs.
    nonisolated(unsafe) private static var depthTexture: MTLTexture?

    private static func depthTexture(like color: MTLTexture) -> MTLTexture {
        if let depthTexture, depthTexture.width == color.width { return depthTexture }
        depthTexture = newDepth(like: color)
        return depthTexture!
    }

    private static func newDepth(like color: MTLTexture) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: color.width, height: color.height, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = .memoryless
        return device.makeTexture(descriptor: descriptor)!
    }

    // MARK: A frame

    static func draw(_ orb: OrbMotion, in drawable: CAMetalDrawable) {
        guard let commands = OrbRenderer.queue.makeCommandBuffer() else { return }
        encode(orb, to: drawable.texture, depth: depthTexture(like: drawable.texture), commands)
        commands.present(drawable)
        commands.commit()
    }

    /// The character at rest, drawn once.
    static func picture(_ style: CharacterStyle, side: Int, dark: Bool) async -> CGImage {
        var orb = OrbMotion()
        orb.character.style = style
        // After two seconds a curious one looks elsewhere.
        for _ in 0..<120 { orb.advance(1 / 60, size: SIMD2(Float(side), Float(side)), dark: dark) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        descriptor.usage = .renderTarget
        let texture = device.makeTexture(descriptor: descriptor)!, commands = OrbRenderer.queue.makeCommandBuffer()!
        encode(orb, to: texture, depth: newDepth(like: texture), commands)
        commands.commit()
        await commands.completed()
        let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )!
        texture.getBytes(context.data!, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        return context.makeImage()!
    }

    static func encode(_ orb: OrbMotion, to texture: MTLTexture, depth: MTLTexture, _ commands: MTLCommandBuffer) {
        let made = made
        var uniforms = orb.uniforms, body = orb.character.uniforms
        let compute = commands.makeComputeCommandEncoder()!
        compute.setComputePipelineState(made.shape)
        compute.setBuffer(made.points, offset: 0, index: 0)
        compute.setBuffer(made.fleeces, offset: 0, index: 1)
        compute.setBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 2)
        compute.setBytes(&body, length: MemoryLayout<CharacterUniforms>.stride, index: 3)
        compute.dispatchThreads(MTLSize(width: points, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        compute.endEncoding()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        encoder.setFragmentTexture(made.fibres, index: 0)
        encoder.setFragmentTexture(made.turns, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&body, length: MemoryLayout<CharacterUniforms>.stride, index: 1)

        var reach = Float(OrbView.margin)
        encoder.setDepthStencilState(made.above)
        encoder.setRenderPipelineState(made.ground)
        encoder.setVertexBytes(&reach, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        let balls = orb.knots.map(CharacterBall.init)
        if !balls.isEmpty {
            encoder.setVertexBytes(balls, length: MemoryLayout<CharacterBall>.stride * balls.count, index: 1)
            encoder.setRenderPipelineState(made.tie)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 48, instanceCount: balls.count)
            encoder.setRenderPipelineState(made.ball)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: balls.count)
        }

        // The skin, the eyes in it, then the wool from its roots to its tips.
        var share = SIMD2(Float(layers), 0.038)
        func drawWool(_ count: Int, from first: Int) {
            encoder.setRenderPipelineState(made.wool)
            encoder.setCullMode(.back)
            encoder.setVertexBuffer(made.fleeces, offset: 0, index: 0)
            encoder.setVertexBytes(&share, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: 6 * 6 * cells * cells, indexType: .uint16, indexBuffer: made.corners, indexBufferOffset: 0,
                instanceCount: count, baseVertex: 0, baseInstance: first
            )
        }
        encoder.setDepthStencilState(made.solid)
        drawWool(1, from: 0)
        encoder.setRenderPipelineState(made.eye)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
        encoder.setVertexBytes(&body, length: MemoryLayout<CharacterUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 2)
        encoder.setDepthStencilState(made.soft)
        drawWool(layers - 1, from: 1)
        encoder.endEncoding()
    }
}

/// One thread of T3, a small ball of the same wool: `Ball` in Character.metal.
private struct CharacterBall {
    let place: SIMD2<Float>
    let size, waits, grown, seed: Float

    init(_ knot: OrbMotion.Knot) {
        (place, size, waits, grown) = (knot.place, knot.size, knot.warmth, min(1, max(0, knot.reach)))
        seed = Float(KnotLoop(id: knot.id).lean)
    }
}
