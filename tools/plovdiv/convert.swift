// convert.swift <in> <out> <width> [linear]
// Default: HDR (PQ) → SDR sRGB, 16-bit PNG. "linear": extended-linear sRGB float TIFF (HDR kept).
// Scaled to <width> with Lanczos.
import CoreImage
import Foundation

let args = CommandLine.arguments
let input = URL(fileURLWithPath: args[1]), output = URL(fileURLWithPath: args[2])
let width = Double(args[3])!
let linear = args.count > 4 && args[4] == "linear"

let opts: [CIImageOption: Any] = linear ? [.expandToHDR: true, .applyOrientationProperty: true]
                                        : [.toneMapHDRtoSDR: true, .applyOrientationProperty: true]
guard var image = CIImage(contentsOf: input, options: opts) else { fatalError("cannot read \(input.path)") }
let scale = width / image.extent.width
let f = CIFilter(name: "CILanczosScaleTransform")!
f.setValue(image, forKey: kCIInputImageKey)
f.setValue(scale, forKey: kCIInputScaleKey)
f.setValue(1.0, forKey: kCIInputAspectRatioKey)
image = f.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: (image.extent.width * scale).rounded(.down),
                                           height: (image.extent.height * scale).rounded(.down)))
let ctx = CIContext(options: [.workingFormat: CIFormat.RGBAf])
if linear {
    let cs = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    try ctx.writeTIFFRepresentation(of: image, to: output, format: .RGBAf, colorSpace: cs)
} else {
    try ctx.writePNGRepresentation(of: image, to: output, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
}
print("wrote \(output.lastPathComponent) \(Int(image.extent.width))x\(Int(image.extent.height))")
