import CoreImage.CIFilterBuiltins

enum KeyCodePicture {
  static func image(of code: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(code.utf8)
    guard let output = filter.outputImage else { return nil }
    return CIContext().createCGImage(output, from: output.extent)
  }
}
