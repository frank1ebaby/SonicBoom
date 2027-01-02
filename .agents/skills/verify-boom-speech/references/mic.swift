import CoreAudio
import Foundation

let system = AudioObjectID(kAudioObjectSystemObject)
func prop(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}
func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
    var value: UInt32 = 0, size: UInt32 = 4
    var p = prop(selector)
    guard AudioObjectGetPropertyData(object,&p,0,nil,&size,&value) == noErr else { return 0 }
    return value
}
func route(_ change: Bool) {
    var query = prop(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system,&query,0,nil,&size) == noErr else { exit(2) }
    var devices = [AudioObjectID](repeating:0,count:Int(size)/4)
    guard AudioObjectGetPropertyData(system,&query,0,nil,&size,&devices) == noErr else { exit(2) }
    let found = devices.filter { device in
        var streams = prop(kAudioDevicePropertyStreams)
        streams.mScope = kAudioDevicePropertyScopeOutput
        var bytes: UInt32 = 0
        return number(device,kAudioDevicePropertyTransportType)==kAudioDeviceTransportTypeBuiltIn &&
          AudioObjectGetPropertyDataSize(device,&streams,0,nil,&bytes)==noErr && bytes>0
    }
    guard found.count == 1, var builtin = found.first else { exit(2) }
    let key = kAudioHardwarePropertyDefaultOutputDevice
    if change && number(system,key) != builtin {
        var output = prop(key)
        guard AudioObjectSetPropertyData(system,&output,0,nil,4,&builtin) == noErr else { exit(2) }
        Thread.sleep(forTimeInterval:0.35)
    }
    guard number(system,key)==builtin else {
        FileHandle.standardError.write(Data("Built-in output is not selected.\n".utf8))
        exit(2)
    }
}
import AVFoundation
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}
final class Listener: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    var ready = false
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = sample.dataBuffer, let f = sample.formatDescription?.audioStreamBasicDescription else { return }
        guard f.mFormatID == kAudioFormatLinearPCM, f.mChannelsPerFrame == 1, f.mSampleRate == 16000,
              f.mBitsPerChannel == 16, f.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 else {
            fail("Unexpected input format")
        }
        let count = CMBlockBufferGetDataLength(block)
        guard count > 0 else { return }
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!)
        }
        guard status == noErr else { fail("Audio copy failed") }
        if !ready {
            guard data.contains(where: { $0 != 0 }) else { return }
            FileHandle.standardError.write(Data("READY\n".utf8))
            ready = true
        }
        FileHandle.standardOutput.write(data)
    }
}
guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
    fail("The calling app needs microphone access in System Settings.")
}
guard let device = AVCaptureDevice.default(for: .audio) else { fail("No default microphone") }
FileHandle.standardError.write(Data("Input: \(device.localizedName)\n".utf8))
let mini = CommandLine.arguments.contains("--mini")
if mini {
    guard device.localizedName == "X6-C" else { fail("Select the X6-C input first") }
    route(true)
}
let session = AVCaptureSession()
let input = try AVCaptureDeviceInput(device: device)
let output = AVCaptureAudioDataOutput()
let listener = Listener()
let queue = DispatchQueue(label: "voice.check")
output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
                        AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
output.setSampleBufferDelegate(listener, queue: queue)
guard session.canAddInput(input) else { fail("Cannot use microphone") }
session.addInput(input)
guard session.canAddOutput(output) else { fail("Cannot add audio output") }
session.addOutput(output)
session.startRunning()
if mini {
    Thread.sleep(forTimeInterval:0.6)
    route(true)
}
_ = readLine()
if mini { route(false) }
session.stopRunning()
if mini { route(true) }
queue.sync {}
