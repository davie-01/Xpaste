// 把渲染好的循环帧打成应用里用的帧图集（HEIC，带透明）。
// 用法：OrbPack 帧目录 输出.heic|输出.png [格边长=96] [裁切=0.9]
//   裁切：从每帧正中裁出这个比例的正方形（球连同变形都在里面），再缩到格边长。
//   图集按 15 列排，帧号从左到右、从上到下。打印每帧透明区域的最大外框，用来确认裁切没切到球。
import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3 else { print("用法：OrbPack 帧目录 输出.heic [格边长] [裁切]"); exit(1) }
let dir = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2])
let cell = args.count > 3 ? Int(args[3])! : 96
let crop = args.count > 4 ? Double(args[4])! : 0.9
let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasPrefix("frame_") && $0.pathExtension == "png" }
    .sorted { Int($0.deletingPathExtension().lastPathComponent.dropFirst(6))! < Int($1.deletingPathExtension().lastPathComponent.dropFirst(6))! }
let cols = 15, rows = (files.count + cols - 1) / cols
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let atlas = CGContext(data: nil, width: cols * cell, height: rows * cell, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
atlas.interpolationQuality = .high
var reach = 0.0  // 球离帧中心最远处，占半帧宽的比例
for (i, url) in files.enumerated() {
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    let w = image.width, h = image.height
    // 量透明外框
    let probe = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    probe.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = probe.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 {
        reach = max(reach, abs(Double(x) + 0.5 - Double(w) / 2) / (Double(w) / 2), abs(Double(y) + 0.5 - Double(h) / 2) / (Double(h) / 2))
    } }
    let side = Double(w) * crop
    let source = image.cropping(to: CGRect(x: (Double(w) - side) / 2, y: (Double(h) - side) / 2, width: side, height: side))!
    let col = i % cols, row = i / cols
    atlas.draw(source, in: CGRect(x: col * cell, y: (rows - 1 - row) * cell, width: cell, height: cell))
}
print("帧数 \(files.count)，球最远到半帧宽的 \(String(format: "%.3f", reach))，裁切 \(crop)\(reach < crop ? "" : "（切到球了！）")")
// 扩展名是 .png 时写 PNG（给网页演示用，浏览器读不了 HEIC），否则写 HEIC。
let type = out.pathExtension.lowercased() == "png" ? UTType.png : UTType.heic
let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, atlas.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
guard CGImageDestinationFinalize(dest) else { print("写图集失败"); exit(1) }
let size = (try FileManager.default.attributesOfItem(atPath: out.path)[.size] as! Int)
print("图集 \(cols * cell)×\(rows * cell)，\(size / 1024) KB：\(out.path)")
