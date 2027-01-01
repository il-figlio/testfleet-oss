// Usage: xcrun swift -O lab_diff.swift before.png after.png diff.png
import Foundation
import CoreGraphics
import ImageIO

enum CompareError: Error { case invalid, size, write }

func image(_ name: String) throws -> CGContext {
    let url = URL(fileURLWithPath: name)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width <= 8192, image.height <= 8192,
          let context = CGContext(data: nil, width: image.width, height: image.height,
              bitsPerComponent: 8, bytesPerRow: image.width * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CompareError.invalid }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context
}

do {
    let args = CommandLine.arguments
    guard args.count == 4 else { throw CompareError.invalid }
    let old = try image(args[1]), new = try image(args[2])
    guard old.width == new.width, old.height == new.height else { throw CompareError.size }
    let count = old.width * old.height
    let a = old.data!.assumingMemoryBound(to: UInt8.self)
    let b = new.data!.assumingMemoryBound(to: UInt8.self)
    var changed = 0
    for i in stride(from: 0, to: count * 4, by: 4) {
        if abs(Int(a[i]) - Int(b[i])) > 12 ||
            abs(Int(a[i+1]) - Int(b[i+1])) > 12 ||
            abs(Int(a[i+2]) - Int(b[i+2])) > 12 {
            changed += 1
            b[i] = 255; b[i+1] = 26; b[i+2] = 92
        } else {
            b[i] /= 3; b[i+1] /= 3; b[i+2] /= 3
        }
    }
    let url = URL(fileURLWithPath: args[3])
    guard let diff = new.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw CompareError.write }
    CGImageDestinationAddImage(destination, diff, nil)
    guard CGImageDestinationFinalize(destination) else { throw CompareError.write }
    print(Double(changed) * 100 / Double(count))
    withExtendedLifetime(old) {}
} catch {
    exit(1)
}
