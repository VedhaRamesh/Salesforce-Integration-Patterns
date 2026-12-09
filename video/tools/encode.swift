// Encode numbered JPEG frames into an H.264 MP4 and mux an audio file under it.
// Built-in macOS only (AVFoundation), no ffmpeg needed.
// Usage: swift encode.swift <framesDir> <fps> <audio.m4a|-> <out.mp4> [maxFrames]
import AVFoundation
import CoreGraphics
import ImageIO

let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[1])
let fps = Int32(args[2])!
let audioPath = args[3]
let outURL = URL(fileURLWithPath: args[4])
let maxFrames = args.count > 5 ? Int(args[5])! : Int.max

let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
  .filter { $0.hasSuffix(".jpg") }.sorted().prefix(maxFrames)
guard let first = files.first,
      let src0 = CGImageSourceCreateWithURL(dir.appendingPathComponent(first) as CFURL, nil),
      let img0 = CGImageSourceCreateImageAtIndex(src0, 0, nil) else { fatalError("no frames") }
let W = img0.width, H = img0.height

let videoOnly = outURL.deletingLastPathComponent().appendingPathComponent(".video-only.mp4")
try? FileManager.default.removeItem(at: videoOnly)
let writer = try AVAssetWriter(outputURL: videoOnly, fileType: .mp4)
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
  AVVideoCodecKey: AVVideoCodecType.h264,
  AVVideoWidthKey: W, AVVideoHeightKey: H,
  AVVideoCompressionPropertiesKey: [
    AVVideoAverageBitRateKey: 14_000_000,
    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
    AVVideoMaxKeyFrameIntervalKey: Int(fps) * 2
  ]
])
input.expectsMediaDataInRealTime = false
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
  kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
  kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H
])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)

for (i, name) in files.enumerated() {
  autoreleasepool {
    guard let src = CGImageSourceCreateWithURL(dir.appendingPathComponent(name) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fatalError("bad frame \(name)") }
    while !input.isReadyForMoreMediaData { usleep(2000) }
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
    let buf = pb!
    CVPixelBufferLockBaseAddress(buf, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: W, height: H, bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(buf), space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    CVPixelBufferUnlockBaseAddress(buf, [])
    adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
    if i % 600 == 0 { print("frame", i) }
  }
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { fatalError("writer: \(String(describing: writer.error))") }

// Mux: video track + audio track (trimmed to the video length), passthrough.
let comp = AVMutableComposition()
let vAsset = AVURLAsset(url: videoOnly)
let vTrack = vAsset.tracks(withMediaType: .video)[0]
let dur = vAsset.duration
let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
try cv.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: vTrack, at: .zero)
if audioPath != "-" {
  let aAsset = AVURLAsset(url: URL(fileURLWithPath: audioPath))
  let aTrack = aAsset.tracks(withMediaType: .audio)[0]
  let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
  try ca.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(dur, aAsset.duration)), of: aTrack, at: .zero)
}
try? FileManager.default.removeItem(at: outURL)
let ex = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough)!
ex.outputURL = outURL
ex.outputFileType = .mp4
ex.exportAsynchronously { done.signal() }
done.wait()
guard ex.status == .completed else { fatalError("export: \(String(describing: ex.error))") }
try? FileManager.default.removeItem(at: videoOnly)
print("wrote", outURL.path, CMTimeGetSeconds(dur), "s")
