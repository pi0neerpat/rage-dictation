import Accelerate
import AVFoundation
import AudioToolbox
import CoreAudio

func levels(in buffer: AVAudioPCMBuffer, emit: (Float, Int) -> Void) {
    guard let samples = buffer.floatChannelData?[0] else { return }
    let frames = Int(buffer.frameLength)
    let window = max(1, Int((buffer.format.sampleRate * 0.02).rounded()))
    // shortcut: chunks share one callback time when the queue delivers more than 20 ms of audio.
    let chunks = (frames + window - 1) / window
    for chunk in 0..<chunks {
        let start = chunk * frames / chunks
        let end = (chunk + 1) * frames / chunks
        var rms: Float = 0
        vDSP_rmsqv(samples + start * buffer.stride, vDSP_Stride(buffer.stride),
                   &rms, vDSP_Length(end - start))
        emit(rms > 0 ? 20 * log10(rms) : -120, end)
    }
}

let captureFrames: UInt32 = 512

func checkAudio(_ status: OSStatus) throws {
    if status != noErr {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}

func requestInputBufferSize(measure: Bool) -> () -> Void {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                     0, nil, &size, &device) == noErr,
          device != kAudioObjectUnknown else {
        FileHandle.standardError.write(Data("Input device buffer: unavailable\n".utf8))
        if measure {
            FileHandle.standardError.write(Data("Input device latency and safety offset: unavailable\n".utf8))
        }
        return {}
    }

    var range = AudioValueRange()
    address.mSelector = kAudioDevicePropertyBufferFrameSizeRange
    size = UInt32(MemoryLayout<AudioValueRange>.size)
    let rangeStatus = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &range)
    address.mSelector = kAudioDevicePropertyBufferFrameSize
    size = UInt32(MemoryLayout<UInt32>.size)
    var original: UInt32 = 0
    let originalStatus = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &original)
    var setStatus: OSStatus?
    if rangeStatus == noErr, originalStatus == noErr {
        var requested = UInt32(min(max(Double(captureFrames), range.mMinimum), range.mMaximum))
        if requested != original {
            setStatus = AudioObjectSetPropertyData(device, &address, 0, nil, size, &requested)
        }
    }

    var granted: UInt32 = 0
    let grantedStatus = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &granted)
    let rangeText = rangeStatus == noErr ? "\(Int(range.mMinimum))–\(Int(range.mMaximum)) frames" : "unavailable"
    let grantedText = grantedStatus == noErr ? "\(granted) frames" : "unavailable"
    let statusText = setStatus.map { ", set status \($0)" } ?? ""
    let message = "Input device buffer: range \(rangeText), granted \(grantedText)\(statusText); AudioQueue buffer \(captureFrames) frames\n"
    FileHandle.standardError.write(Data(message.utf8))
    if measure {
        for (name, selector) in [("latency", kAudioDevicePropertyLatency),
                                 ("safety offset", kAudioDevicePropertySafetyOffset)] {
            var property = AudioObjectPropertyAddress(mSelector: selector,
                                                       mScope: kAudioDevicePropertyScopeInput,
                                                       mElement: kAudioObjectPropertyElementMain)
            var frames: UInt32 = 0
            var bytes = UInt32(MemoryLayout<UInt32>.size)
            let status = AudioObjectGetPropertyData(device, &property, 0, nil, &bytes, &frames)
            let value = status == noErr ? "\(frames) frames" : "unavailable (status \(status))"
            FileHandle.standardError.write(Data("Input device \(name): \(value)\n".utf8))
        }
    }
    return {
        guard setStatus == noErr, original != granted || grantedStatus != noErr else { return }
        var current: UInt32 = 0
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &current) == noErr,
              grantedStatus != noErr || current == granted else { return }
        _ = AudioObjectSetPropertyData(device, &address, 0, nil, size, &original)
    }
}

func defaultInputSampleRate() -> Double {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var rate: Float64 = 0
    if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr {
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        size = UInt32(MemoryLayout<Float64>.size)
        _ = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
    }
    return rate > 0 ? rate : 48000
}

func record(in directory: URL, measure: Bool, segments: Bool) throws {
    let restoreInputBufferSize = requestInputBufferSize(measure: measure)
    defer { restoreInputBufferSize() }

    // Mono at the device's own rate; creating an AVAudioEngine just to read the format cost ~350 ms per take.
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: defaultInputSampleRate(),
                                     channels: 1, interleaved: true) else {
        throw CocoaError(.fileReadNoPermission)
    }
    let file = segments ? nil : try AVAudioFile(
        forWriting: directory.appendingPathComponent("mic.caf"),
        settings: format.settings,
        commonFormat: format.commonFormat,
        interleaved: format.isInterleaved
    )
    let rawURL = directory.appendingPathComponent("mic.f32")
    if segments { try Data().write(to: rawURL) }
    let raw = segments ? try FileHandle(forWritingTo: rawURL) : nil
    defer { try? raw?.close() }
    var frame: Int64 = 0
    // AudioQueue fills these buffers independently of AVAudioEngine's tap batching.
    let callbackQueue = DispatchQueue(label: "dictate.capture")
    var captureError: Error?
    var stream = format.streamDescription.pointee
    var queue: AudioQueueRef?
    try checkAudio(AudioQueueNewInputWithDispatchQueue(&queue, &stream, 0, callbackQueue) {
        queue, input, timestamp, _, _ in
        let arrival = measure ? AVAudioTime.seconds(forHostTime: mach_absolute_time()) : 0
        guard captureError == nil else { return }
        let bytes = input.pointee.mAudioDataByteSize
        var data = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: format.channelCount, mDataByteSize: bytes, mData: input.pointee.mAudioData))
        do {
            try withUnsafePointer(to: &data) { data in
                guard bytes > 0 else { return }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: data) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                buffer.frameLength = bytes / format.streamDescription.pointee.mBytesPerFrame
                try file?.write(from: buffer)
                if let raw {
                    try raw.write(contentsOf: Data(bytes: input.pointee.mAudioData, count: Int(bytes)))
                }
                levels(in: buffer) { level, end in
                    let line = "lavfi.astats.Overall.RMS_level=\(level)"
                    let beforeWrite = measure ? AVAudioTime.seconds(forHostTime: mach_absolute_time()) : 0
                    let stamp = measure ? " \(UInt64(beforeWrite * 1e9))" : ""
                    let position = segments ? " @\(frame + Int64(end))" : ""
                    FileHandle.standardOutput.write(Data("\(line)\(stamp)\(position)\n".utf8))
                    guard measure else { return }
                    let emitted = AVAudioTime.seconds(forHostTime: mach_absolute_time())
                    let when = timestamp.pointee
                    let audioStart = AVAudioTime.seconds(forHostTime: when.mHostTime)
                    let pipeline = when.mFlags.contains(.hostTimeValid) ? (arrival - audioStart) * 1000 : Double.nan
                    let audioEnd = audioStart + Double(end) / format.sampleRate
                    let audioAge = pipeline.isNaN ? Double.nan : (emitted - audioEnd) * 1000
                    let metrics = "TIMING\(stamp) \(arrival) \(buffer.frameLength) \(format.sampleRate) \(pipeline) \((emitted - arrival) * 1000) \((emitted - beforeWrite) * 1000) \(audioAge)\n"
                    FileHandle.standardError.write(Data(metrics.utf8))
                }
                frame += Int64(buffer.frameLength)
            }
            let status = AudioQueueEnqueueBuffer(queue, input, 0, nil)
            if status != kAudioQueueErr_EnqueueDuringReset { try checkAudio(status) }
        } catch {
            captureError = error
        }
    })
    guard let queue else { throw CocoaError(.fileReadUnknown) }
    defer { AudioQueueDispose(queue, true) }
    // Leave enough empty buffers queued to absorb a 100 ms VM delivery burst at 48 kHz.
    for _ in 0..<12 {
        var buffer: AudioQueueBufferRef?
        try checkAudio(AudioQueueAllocateBuffer(queue, captureFrames * stream.mBytesPerFrame, &buffer))
        guard let buffer else { throw CocoaError(.fileReadUnknown) }
        try checkAudio(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
    }
    try checkAudio(AudioQueueStart(queue, nil))
    if segments { print("RATE \(Int(format.sampleRate))"); fflush(stdout) }
    try Data().write(to: directory.appendingPathComponent("ready"))
    let stop = directory.appendingPathComponent("stop").path
    while !FileManager.default.fileExists(atPath: stop) {
        if let error = callbackQueue.sync(execute: { captureError }) { throw error }
        Thread.sleep(forTimeInterval: 0.02)
    }
    try checkAudio(AudioQueueStop(queue, true))
    if let error = callbackQueue.sync(execute: { captureError }) { throw error }
}

if CommandLine.arguments[1] == "--test-cadence" {
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
    buffer.frameLength = 4_800
    let samples = buffer.floatChannelData![0]
    for frame in 0..<4_800 {
        samples[frame] = frame < 960 ? 0 : 0.25
    }
    var count = 0
    for _ in 0..<10 {
        levels(in: buffer) { level, end in
            let silence = end == 960
            precondition(silence ? level == -120 : abs(level - (-12.0412)) < 0.001)
            precondition(end == (count % 5 + 1) * 960)
            count += 1
        }
    }
    precondition(count >= 40)
    print("10 buffers/s, \(count) readings/s at \(format.sampleRate) Hz (synthetic)")
    exit(0)
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    let segments = CommandLine.arguments.contains("--segments")
    try record(in: directory, measure: CommandLine.arguments.contains("--measure"), segments: segments)
    try Data("0\n".utf8).write(to: directory.appendingPathComponent("result"), options: .atomic)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
