// Draws the visualization's effects (Resources/visual.metal) with Metal. It knows
// nothing of windows: it gets the sound, the time passed and a texture to draw into,
// so Tests/visual-frames.sh can look at single pictures.

import Metal

/// `Uniforms` in visual.metal: the same floats in the same order.
struct VisualUniforms {
    var time: Float = 0
    var k: Float = 1
    var aspect: Float = 1
    var hue: Float = 0.6
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var beat: Float = 0
    var level: Float = 0
    var flow: Float = 0
    var gain: Float = 1
    var scroll: Float = 0
    var height: Float = 1
    var width: Float = 1
    var beats: Float = 0
    var energy: Float = 0
}

final class VisualRenderer {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    static let changeSeconds: Float = 2.6

    private static let lightFormat = MTLPixelFormat.rgba16Float
    private static let historyRows = 256
    /// Rows of the history written a second.
    private static let rowsPerSecond: Float = 40

    enum Failure: Error {
        case noFunction(String)
        case noTexture
    }

    private struct Paint {
        let background: MTLRenderPipelineState
        /// Points, lines or ground on top.
        let shapes: MTLRenderPipelineState?
    }

    /// One effect with its two pictures, the last one and the next.
    private final class Layer {
        let effect: VisualEffect
        var last: MTLTexture
        var next: MTLTexture

        init(effect: VisualEffect, last: MTLTexture, next: MTLTexture) {
            self.effect = effect
            self.last = last
            self.next = next
        }
    }

    let device: MTLDevice
    private let paints: [VisualEffect: Paint]
    private let blend: MTLRenderPipelineState
    private let bright: MTLRenderPipelineState
    private let blur: MTLRenderPipelineState
    private let finish: MTLRenderPipelineState
    private let history: MTLTexture

    private var uniforms = VisualUniforms()
    private var rowsWritten = 0
    private var beatCount: Float = 0
    private var size = (width: 0, height: 0)
    private var current: Layer?
    private var leaving: Layer?
    /// 0...1 through a change of effects.
    private var change: Float = 1
    private var mixed: MTLTexture?
    private var glow: [MTLTexture] = []

    /// Compiles the effects: takes a moment, so not on the main thread.
    init(device: MTLDevice, source: String) throws {
        self.device = device
        let options = MTLCompileOptions()
        options.languageVersion = .version2_0
        let library = try device.makeLibrary(source: source, options: options)
        func state(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, adds: Bool = false) throws
            -> MTLRenderPipelineState {
            guard let v = library.makeFunction(name: vertex) else { throw Failure.noFunction(vertex) }
            guard let f = library.makeFunction(name: fragment) else { throw Failure.noFunction(fragment) }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = v
            descriptor.fragmentFunction = f
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = format
            target.isBlendingEnabled = adds
            target.sourceRGBBlendFactor = .one
            target.destinationRGBBlendFactor = .one
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        let light = VisualRenderer.lightFormat
        var paints: [VisualEffect: Paint] = [:]
        for effect in VisualEffect.allCases {
            let shapes: MTLRenderPipelineState?
            switch effect {
            case .galaxy: shapes = try state("star", "dot_light", light, adds: true)
            case .orbits: shapes = try state("orbit", "line_light", light, adds: true)
            case .landscape: shapes = try state("ground", "paint_ground", light)
            default: shapes = nil
            }
            paints[effect] = Paint(background: try state("screen", "paint_\(effect.rawValue)", light), shapes: shapes)
        }
        self.paints = paints
        blend = try state("screen", "blend", light)
        bright = try state("screen", "bright", light)
        blur = try state("screen", "blur", light)
        finish = try state("screen", "finish", VisualRenderer.pixelFormat)

        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: SoundPicture.bands, height: VisualRenderer.historyRows, mipmapped: false)
        // Filtered, which every Mac's graphics can do with 16 bits but not with 32.
        description.pixelFormat = .r16Unorm
        description.usage = .shaderRead
        guard let history = device.makeTexture(descriptor: description) else { throw Failure.noTexture }
        self.history = history
        let empty = [UInt16](repeating: 0, count: SoundPicture.bands * VisualRenderer.historyRows)
        history.replace(region: MTLRegionMake2D(0, 0, SoundPicture.bands, VisualRenderer.historyRows), mipmapLevel: 0,
                        withBytes: empty, bytesPerRow: SoundPicture.bands * 2)
    }

    /// The effect shown (or being changed to).
    private(set) var effect = VisualEffect.nebula

    /// Changes to `effect`: over a moment, or at once.
    func show(_ effect: VisualEffect, gently: Bool = true) {
        self.effect = effect
        guard gently, current != nil else {
            current = nil
            leaving = nil
            change = 1
            return
        }
    }

    /// Draws one picture into `target` with the light at `light` (0...1).
    func draw(_ sound: SoundPicture, seconds: Float, light: Float, into target: MTLTexture,
              with commands: MTLCommandBuffer) throws {
        try resize(target.width, target.height)
        advance(sound, seconds: seconds)
        try changeLayers(seconds: seconds, with: commands)
        guard let current = current else { return }
        paint(current, sound, with: commands)
        if let leaving = leaving {
            paint(leaving, sound, with: commands)
        }
        var picture = current.next
        if let leaving = leaving, let mixed = mixed {
            pass(blend, into: mixed, reading: [leaving.next, current.next], value: change, with: commands)
            picture = mixed
        }
        pass(bright, into: glow[0], reading: [picture], value: Float(0), with: commands)
        // Twice, the second time wider: a soft glow from two small blurs.
        for wide: Float in [1, 2.6] {
            pass(blur, into: glow[1], reading: [glow[0]], value: SIMD2<Float>(wide, 0), with: commands)
            pass(blur, into: glow[0], reading: [glow[1]], value: SIMD2<Float>(0, wide), with: commands)
        }
        pass(finish, into: target, reading: [picture, glow[0]], value: light, with: commands)
        for layer in [current, leaving].compactMap({ $0 }) {
            swap(&layer.last, &layer.next)
        }
    }

    /// Gives the pictures' memory back until the next `draw`.
    func rest() {
        size = (0, 0)
        glow = []
        mixed = nil
        current = nil
        leaving = nil
        change = 1
    }

    // MARK: parts of a picture

    private func advance(_ sound: SoundPicture, seconds: Float) {
        uniforms.time += seconds
        uniforms.k = min(seconds * 60, 6)
        uniforms.aspect = Float(size.width) / Float(size.height)
        uniforms.width = Float(size.width)
        uniforms.height = Float(size.height)
        uniforms.hue = (uniforms.time / 97 + 0.62).truncatingRemainder(dividingBy: 1)
        uniforms.bass = sound.bass
        uniforms.mid = sound.mid
        uniforms.treble = sound.treble
        // A new beat rises over a few pictures: a jolt, not a flash.
        let rise = sound.beat > uniforms.beat ? 1 - exp(-seconds / 0.035) : 1
        uniforms.beat += (sound.beat - uniforms.beat) * rise
        if sound.beat == 1 { beatCount += 1 }
        uniforms.beats += (beatCount - uniforms.beats) * (1 - exp(-seconds / 0.3))
        uniforms.level = sound.level
        let playing: Float = sound.level > 0.0003 ? 1 : 0
        uniforms.energy += (playing - uniforms.energy) * (1 - exp(-seconds / 0.4))
        uniforms.flow += seconds * (0.35 + 0.95 * sound.bass)
        let peak = sound.wave.reduce(Float(0)) { max($0, abs($1)) }
        let gain = min(5, 0.8 / max(peak, 0.05))
        uniforms.gain += (gain - uniforms.gain) * (1 - exp(-seconds / (gain < uniforms.gain ? 0.08 : 1.2)))
        uniforms.scroll += seconds * VisualRenderer.rowsPerSecond
        remember(sound)
    }

    /// Writes the spectrum into the history's rows up to now.
    private func remember(_ sound: SoundPicture) {
        let now = Int(uniforms.scroll) + 1
        rowsWritten = max(rowsWritten, now - VisualRenderer.historyRows)
        let row = sound.bands.map { UInt16(max(0, min(1, $0)) * 65535) }
        while rowsWritten <= now {
            history.replace(region: MTLRegionMake2D(0, rowsWritten % VisualRenderer.historyRows, row.count, 1),
                            mipmapLevel: 0, withBytes: row, bytesPerRow: row.count * 2)
            rowsWritten += 1
        }
    }

    private func texture(_ width: Int, _ height: Int) throws -> MTLTexture {
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: VisualRenderer.lightFormat, width: max(1, width), height: max(1, height), mipmapped: false)
        description.usage = [.shaderRead, .renderTarget]
        description.storageMode = .private
        guard let texture = device.makeTexture(descriptor: description) else { throw Failure.noTexture }
        return texture
    }

    private func resize(_ width: Int, _ height: Int) throws {
        guard size != (width, height) else { return }
        size = (width, height)
        glow = [try texture(width / 4, height / 4), try texture(width / 4, height / 4)]
        mixed = nil
        // The trails start again; not worth a copy.
        current = nil
        leaving = nil
        change = 1
    }

    private func layer(_ effect: VisualEffect, with commands: MTLCommandBuffer) throws -> Layer {
        let layer = Layer(effect: effect, last: try texture(size.width, size.height),
                          next: try texture(size.width, size.height))
        // New memory holds anything.
        encode(into: layer.last, clears: true, with: commands) { _ in }
        return layer
    }

    private func changeLayers(seconds: Float, with commands: MTLCommandBuffer) throws {
        if leaving != nil {
            change += seconds / VisualRenderer.changeSeconds
            if change >= 1 {
                change = 1
                leaving = nil
                mixed = nil
            }
        }
        if current == nil {
            current = try layer(effect, with: commands)
        } else if current?.effect != effect, leaving == nil {
            // While one change runs the next one waits for its end.
            let new = try layer(effect, with: commands)
            mixed = try texture(size.width, size.height)
            leaving = current
            current = new
            change = 0
        }
    }

    private func paint(_ layer: Layer, _ sound: SoundPicture, with commands: MTLCommandBuffer) {
        guard let paint = paints[layer.effect] else { return }
        encode(into: layer.next, clears: false, with: commands) { encoder in
            self.set(encoder, sound)
            encoder.setFragmentTexture(layer.last, index: 0)
            encoder.setFragmentTexture(self.history, index: 1)
            encoder.setRenderPipelineState(paint.background)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            guard let shapes = paint.shapes else { return }
            encoder.setRenderPipelineState(shapes)
            switch layer.effect {
            case .galaxy:
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 14_000)
            case .orbits:
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (SoundPicture.wave - 40),
                                       instanceCount: 3)
            case .landscape:
                encoder.setVertexTexture(self.history, index: 1)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * 97, instanceCount: 72)
            default:
                break
            }
        }
    }

    private func set(_ encoder: MTLRenderCommandEncoder, _ sound: SoundPicture) {
        let size = MemoryLayout<VisualUniforms>.stride
        encoder.setVertexBytes(&uniforms, length: size, index: 0)
        encoder.setFragmentBytes(&uniforms, length: size, index: 0)
        let bands = sound.bands.count * MemoryLayout<Float>.stride
        encoder.setVertexBytes(sound.bands, length: bands, index: 1)
        encoder.setFragmentBytes(sound.bands, length: bands, index: 1)
        // 4096 bytes: as much as set…Bytes takes.
        let wave = sound.wave.count * MemoryLayout<Float>.stride
        encoder.setVertexBytes(sound.wave, length: wave, index: 2)
        encoder.setFragmentBytes(sound.wave, length: wave, index: 2)
    }

    private func pass<T>(_ state: MTLRenderPipelineState, into target: MTLTexture, reading: [MTLTexture],
                         value: T, with commands: MTLCommandBuffer) {
        encode(into: target, clears: false, with: commands) { encoder in
            var value = value
            encoder.setRenderPipelineState(state)
            encoder.setFragmentBytes(&self.uniforms, length: MemoryLayout<VisualUniforms>.stride, index: 0)
            withUnsafeBytes(of: &value) { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 3) }
            for (i, texture) in reading.enumerated() {
                encoder.setFragmentTexture(texture, index: i)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    private func encode(into target: MTLTexture, clears: Bool, with commands: MTLCommandBuffer,
                        _ body: (MTLRenderCommandEncoder) -> Void) {
        let description = MTLRenderPassDescriptor()
        description.colorAttachments[0].texture = target
        description.colorAttachments[0].loadAction = clears ? .clear : .dontCare
        description.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: description) else { return }
        body(encoder)
        encoder.endEncoding()
    }
}
