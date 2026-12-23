import CoreImage
import Foundation
// Usage: swift qr.swift <text> <output.png> (generated offline, no website involved)
let f = CIFilter(name: "CIQRCodeGenerator")!
f.setValue(CommandLine.arguments[1].data(using: .utf8)!, forKey: "inputMessage")
let q = f.outputImage!
let bg = CIImage(color: .white).cropped(to: q.extent.insetBy(dx: -4, dy: -4))
let i = q.composited(over: bg).samplingNearest().transformed(by: CGAffineTransform(scaleX: 14, y: 14))
try CIContext().writePNGRepresentation(of: i, to: URL(fileURLWithPath: CommandLine.arguments[2]), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
