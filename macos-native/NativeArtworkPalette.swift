import Foundation
import SwiftUI
import ImageIO
import CoreGraphics
import JavaScriptCore

// Values come from the same Material tonal-spot roles as the Flutter reference.
struct NativeArtworkPalette: Sendable {
  let roles: [String: UInt32]
  static let initial = NativeArtworkPalette(roles: [:])

  private func color(_ role: String, _ fallback: Color) -> Color {
    guard let argb = roles[role] else { return fallback }
    return Color(red: Double((argb >> 16) & 255)/255, green: Double((argb >> 8) & 255)/255,
      blue: Double(argb & 255)/255)
  }
  var surface: Color { color("surface",NativeChrome.surface) }
  var lowest: Color { color("surfaceContainerLowest",NativeChrome.lowest) }
  var high: Color { color("surfaceContainerHigh",NativeChrome.high) }
  var low: Color { color("surfaceContainerLow",NativeChrome.high) }
  var primary: Color { color("primary",NativeChrome.primary) }
  var primaryContainer: Color { color("primaryContainer",NativeChrome.primaryContainer) }
  var onPrimary: Color { color("onPrimary",NativeChrome.onPrimary) }
  var onPrimaryContainer: Color { color("onPrimaryContainer",NativeChrome.onPrimaryContainer) }
  var onSurface: Color { color("onSurface",Color(red:231/255,green:224/255,blue:234/255)) }
  var variant: Color { color("onSurfaceVariant",NativeChrome.variant) }
  var outline: Color { color("outlineVariant",NativeChrome.outline) }
  var skip: Color {
    guard let argb = roles["primaryContainer"] else { return NativeChrome.skip }
    return Color(red: Double((argb >> 16) & 255)*0.75/255,
      green: Double((argb >> 8) & 255)*0.75/255, blue: Double(argb & 255)*0.75/255)
  }

  static func calculate(_ data: Data?) -> NativeArtworkPalette? {
    var pixels = [UInt32]()
    if let data,
       let source = CGImageSourceCreateWithData(data as CFData,nil),
       let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 96
       ] as CFDictionary) {
      let width = image.width, height = image.height
      var rgba = [UInt8](repeating:0,count:width*height*4)
      rgba.withUnsafeMutableBytes { buffer in
        if let context = CGContext(data:buffer.baseAddress,width:width,height:height,bitsPerComponent:8,
          bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) {
          context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
      }
      pixels.reserveCapacity(width*height)
      for i in stride(from:0,to:rgba.count,by:4) where rgba[i+3] == 255 {
        pixels.append(0xff000000 | (UInt32(rgba[i]) << 16) | (UInt32(rgba[i+1]) << 8) | UInt32(rgba[i+2]))
      }
    }
    guard let url = Bundle.main.resourceURL?.appendingPathComponent("ui-color/palette.js"),
      let script = try? String(contentsOf:url,encoding:.utf8),
      let context = JSContext(),
      let json = try? JSONEncoder().encode(pixels),
      let argument = String(data:json,encoding:.utf8) else { return nil }
    context.evaluateScript(script)
    guard context.exception == nil,
      let result = context.objectForKeyedSubscript("auralisPalette")?.call(withArguments:[argument]),
      let string = result.toString(),let bytes = string.data(using:.utf8),
      let roles = try? JSONDecoder().decode([String:UInt32].self,from:bytes) else { return nil }
    return NativeArtworkPalette(roles:roles)
  }
}
