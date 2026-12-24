// Draws single pictures of every effect without a window, to look at them:
//   visual-frames <visual.metal> <frames from crates/core/examples/visual-dump.rs> <folder>
//                 [width height] [effect …]
// and prints what one picture costs the graphics chip.

import CoreGraphics
import Foundation
import ImageIO
import Metal

@main
enum VisualFrames {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 4, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            print("no Metal device, or: visual-frames <visual.metal> <frames> <folder> [width height] [effect …]")
            exit(2)
        }
        let source = try String(contentsOfFile: args[1], encoding: .utf8)
        let sound = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        let folder = args[3]
        let size = args.count > 5 ? (Int(args[4])!, Int(args[5])!) : (1280, 720)
        let names = args.dropFirst(6)
        let effects = names.isEmpty ? VisualEffect.allCases : names.map { VisualEffect(rawValue: $0)! }
        let started = Date()
        let renderer = try VisualRenderer(device: device, source: source)
        print(String(format: "compiled in %.0f ms", Date().timeIntervalSince(started) * 1000))

        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: VisualRenderer.pixelFormat, width: size.0, height: size.1, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .managed
        let target = device.makeTexture(descriptor: description)!
        let bytes = (5 + SoundPicture.bands + SoundPicture.wave * 2) * 4
        let count = sound.count / bytes

        /// Draws pictures `from..<to` and saves those in `keep`.
        func run(_ name: String, from: Int, to: Int, keep: Set<Int>, change: (at: Int, to: VisualEffect)? = nil) throws {
            var busy = 0.0
            for i in from..<min(to, count) {
                let frame = SoundPicture(sound.subdata(in: i * bytes..<(i + 1) * bytes))!
                if let change = change, change.at == i { renderer.show(change.to) }
                let commands = queue.makeCommandBuffer()!
                try renderer.draw(frame, seconds: 1 / 60, light: 1, into: target, with: commands)
                if keep.contains(i) {
                    let blit = commands.makeBlitCommandEncoder()!
                    blit.synchronize(resource: target)
                    blit.endEncoding()
                }
                commands.commit()
                commands.waitUntilCompleted()
                if let error = commands.error { throw error }
                if #available(macOS 10.15, *) { busy += commands.gpuEndTime - commands.gpuStartTime }
                if keep.contains(i) { save(target, "\(folder)/\(name)-\(i).png") }
            }
            print(String(format: "%@: %.2f ms of the graphics chip a picture", name, busy / Double(to - from) * 1000))
        }

        let start = 1200
        for effect in effects {
            renderer.show(effect, gently: false)
            try run(effect.rawValue, from: start, to: start + 720, keep: [start + 60, start + 260, start + 480, start + 700])
        }
        if names.isEmpty {
            renderer.show(.nebula, gently: false)
            try run("change", from: start, to: start + 300, keep: [start + 190, start + 230, start + 270],
                    change: (at: start + 150, to: .aurora))
        }
    }

    static func save(_ texture: MTLTexture, _ path: String) {
        let row = texture.width * 4
        var pixels = [UInt8](repeating: 0, count: row * texture.height)
        texture.getBytes(&pixels, bytesPerRow: row, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let image = pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: texture.width, height: texture.height, bitsPerComponent: 8,
                      bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!.makeImage()!
        }
        let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
}
