import Foundation
import RetextEngine

let args = CommandLine.arguments
let inDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "samples")
let outDir = URL(fileURLWithPath: args.count > 2 ? args[2] : "out")
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for f in try FileManager.default.contentsOfDirectory(atPath: inDir.path) where f.hasSuffix(".png") {
    guard let bmp = Bitmap(url: inDir.appendingPathComponent(f)) else { fatalError("cannot read \(f)") }
    try bmp.pngData()!.write(to: outDir.appendingPathComponent(f))
    print("ok \(f) \(bmp.width)x\(bmp.height)")
}
