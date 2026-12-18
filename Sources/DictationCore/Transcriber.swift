import Foundation
import Darwin

public enum Backend: String {
    case local
    case remote
}

public enum Transcriber {
    public static func stopLocalServer() { LocalWhisperServer.shared.stop() }

    public static func prewarmLocalServer(model: String, stateDirectory: URL) {
        let modelURL = ModelCatalog.modelPath(name: model, modelsDir: stateDirectory.appendingPathComponent("models", isDirectory: true))
        guard FileManager.default.fileExists(atPath: modelURL.path),
              let server = localExecutables(stateDirectory: stateDirectory).server else { return }
        _ = try? LocalWhisperServer.shared.start(executable: server, model: modelURL)
    }

    public static func audioStats(samples: [Float]) -> (rmsDBFS: Double, peakDBFS: Double) {
        guard !samples.isEmpty else { return (-120.0, -120.0) }
        var sumSquares = 0.0
        var peak = 0.0
        for raw in samples {
            let value = raw.isFinite ? abs(Double(raw)) : 0.0
            sumSquares += value * value
            if value > peak { peak = value }
        }
        let rms = sqrt(sumSquares / Double(samples.count))
        let rmsDBFS = rms > 1e-6 ? max(-120.0, 20.0 * log10(rms)) : -120.0
        let peakDBFS = peak > 1e-6 ? max(-120.0, 20.0 * log10(peak)) : -120.0
        return (rmsDBFS, peakDBFS)
    }

    public static func isNearSilence(samples: [Float]) -> Bool {
        if samples.isEmpty { return true }
        let stats = audioStats(samples: samples)
        return stats.rmsDBFS < -52.0 && stats.peakDBFS < -38.0
    }

    public static func transcribe(samples: [Float], sampleRate: Int, backend: Backend, model: String,
                                  stateDirectory: URL) throws -> (text: String, elapsed: TimeInterval) {
        let stats = audioStats(samples: samples)
        if samples.isEmpty || (stats.rmsDBFS < -52.0 && stats.peakDBFS < -38.0) {
            return ("", 0)
        }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("rage-dictation-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        try writeWAV(samples: samples, sampleRate: sampleRate, to: wav)
        return try transcribeNormalized(wav: wav, backend: backend, model: model, stateDirectory: stateDirectory,
                                        audioRMSdBFS: stats.rmsDBFS)
    }

    private static func transcribeNormalized(wav: URL, backend: Backend, model: String,
                                             stateDirectory: URL, audioRMSdBFS: Double?) throws -> (text: String, elapsed: TimeInterval) {
        switch backend {
        case .local: return try local(wav: wav, model: model, stateDirectory: stateDirectory, audioRMSdBFS: audioRMSdBFS)
        case .remote:
            stopLocalServer()
            return try remote(wav: wav, model: model, audioRMSdBFS: audioRMSdBFS)
        }
    }

    private static func local(wav: URL, model: String, stateDirectory: URL, audioRMSdBFS: Double?) throws -> (text: String, elapsed: TimeInterval) {
        let modelName = model.hasSuffix(".bin") ? model : model + ".bin"
        guard URL(fileURLWithPath: modelName).lastPathComponent == modelName else {
            throw TranscriptionError.invalidModel(model)
        }
        let modelURL = stateDirectory.appendingPathComponent("models", isDirectory: true).appendingPathComponent(modelName)
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw TranscriptionError.missingModel(modelURL.path)
        }
        let executables = localExecutables(stateDirectory: stateDirectory)
        let started = Date()
        if let server = executables.server {
            do {
                let endpoint = try LocalWhisperServer.shared.start(executable: server, model: modelURL)
                let text = try transcribeWithServer(wav: wav, endpoint: endpoint, audioRMSdBFS: audioRMSdBFS)
                return (text, Date().timeIntervalSince(started))
            } catch {
                LocalWhisperServer.shared.stop()
                if let cli = executables.cli {
                    return try transcribeWithCLI(wav: wav, model: modelURL, cli: cli, audioRMSdBFS: audioRMSdBFS)
                }
                throw error
            }
        }
        LocalWhisperServer.shared.stop()
        guard let cli = executables.cli else { throw TranscriptionError.missingExecutable("whisper-cli or whisper-server") }
        return try transcribeWithCLI(wav: wav, model: modelURL, cli: cli, audioRMSdBFS: audioRMSdBFS)
    }

    private static func transcribeWithCLI(wav: URL, model: URL, cli: URL, audioRMSdBFS: Double?) throws -> (text: String, elapsed: TimeInterval) {
        let outputDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("rage-dictation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        let outputPrefix = outputDirectory.appendingPathComponent("transcript").path
        let arguments = ["-m", model.path, "-f", wav.path, "-of", outputPrefix, "-otxt", "-nt", "-bs", "1", "-bo", "1", "-nf", "-sns"]
        let started = Date()
        let process = Process()
        process.executableURL = cli
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TranscriptionError.processFailed(Int(process.terminationStatus))
        }
        let textURL = URL(fileURLWithPath: outputPrefix + ".txt")
        let text = try String(contentsOf: textURL, encoding: .utf8)
        return (TranscriptFilter.clean(text, audioRMSdBFS: audioRMSdBFS), Date().timeIntervalSince(started))
    }

    private static func transcribeWithServer(wav: URL, endpoint: LocalWhisperServer.Endpoint, audioRMSdBFS: Double?) throws -> String {
        let boundary = "----RageDictation\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        body.append(try Data(contentsOf: wav))
        body.append(Data("\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"response_format\"\r\n\r\nverbose_json\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: endpoint.inferenceURL, timeoutInterval: 180)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try requestData(request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw TranscriptionError.localServerResponse
        }
        return parseServerResponse(data, audioRMSdBFS: audioRMSdBFS)
    }

    public static func parseServerResponse(_ data: Data, audioRMSdBFS: Double?) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let rawSegments = object["segments"] as? [[String: Any]] {
                let segments = rawSegments.map { item in
                    TranscriptSegment(
                        text: item["text"] as? String ?? "",
                        noSpeechProb: (item["no_speech_prob"] as? NSNumber)?.doubleValue,
                        avgLogprob: (item["avg_logprob"] as? NSNumber)?.doubleValue
                    )
                }
                return TranscriptFilter.clean(segments: segments, audioRMSdBFS: audioRMSdBFS)
            }
            if let text = object["text"] as? String {
                return TranscriptFilter.clean(text, audioRMSdBFS: audioRMSdBFS)
            }
        }
        return TranscriptFilter.clean(String(decoding: data, as: UTF8.self), audioRMSdBFS: audioRMSdBFS)
    }

    private static func remote(wav: URL, model: String, audioRMSdBFS: Double?) throws -> (text: String, elapsed: TimeInterval) {
        let modelName = model.hasSuffix(".bin") ? model : model + ".bin"
        guard URL(fileURLWithPath: modelName).lastPathComponent == modelName else {
            throw TranscriptionError.invalidModel(model)
        }
        let configURL = ProcessInfo.processInfo.environment["HOST_MEDIA_CLIENT_CONFIG"]
            .map(URL.init(fileURLWithPath:))
            ?? URL(fileURLWithPath: "/Volumes/My Shared Files/VMShare/.host-media/client.json")
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: String]
        guard let config, let token = config["token"], let base = config["whisper_url"] else {
            throw TranscriptionError.remoteConfig(configURL.path)
        }
        let share = URL(fileURLWithPath: "/Volumes/My Shared Files/VMShare/.dictate", isDirectory: true)
        let jobDirectory = share.appendingPathComponent("take-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: jobDirectory, withIntermediateDirectories: true)
        let remoteWAV = jobDirectory.appendingPathComponent("rec.wav")
        try FileManager.default.copyItem(at: wav, to: remoteWAV)
        defer { try? FileManager.default.removeItem(at: jobDirectory) }
        let stagedModel = share.appendingPathComponent("models", isDirectory: true).appendingPathComponent(modelName)
        let modelArgument = FileManager.default.fileExists(atPath: stagedModel.path) ? stagedModel.path : modelName
        let argv = ["-m", modelArgument, "-f", remoteWAV.path, "-otxt", "-nt", "-bs", "1", "-bo", "1", "-nf"]
        let started = Date()
        let created = try call(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/jobs", token: token, method: "POST", body: ["argv": argv])
        guard let id = created["id"] as? String else { throw TranscriptionError.remoteResponse }
        var job: [String: Any] = [:]
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        while ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            job = try call(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/jobs/\(id)", token: token)
            if ["done", "failed", "cancelled"].contains(job["status"] as? String ?? "") { break }
        }
        guard ["done", "failed", "cancelled"].contains(job["status"] as? String ?? "") else {
            _ = try? call(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/jobs/\(id)/cancel", token: token, method: "POST")
            throw TranscriptionError.remoteJob("timed out")
        }
        guard job["status"] as? String == "done",
              let result = job["result"] as? [String: Any],
              (result["exit_code"] as? Int ?? -1) == 0 else {
            throw TranscriptionError.remoteJob(job["status"] as? String ?? "failed")
        }
        let output = remoteWAV.appendingPathExtension("txt")
        let text = try String(contentsOf: output, encoding: .utf8)
        return (TranscriptFilter.clean(text, audioRMSdBFS: audioRMSdBFS), Date().timeIntervalSince(started))
    }

    private static func call(_ address: String, token: String, method: String = "GET",
                             body: [String: Any]? = nil) throws -> [String: Any] {
        guard let url = URL(string: address) else { throw TranscriptionError.remoteResponse }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<(Data, URLResponse), Error>!
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { result = .failure(error) }
            else if let data, let response { result = .success((data, response)) }
            else { result = .failure(TranscriptionError.remoteResponse) }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        let (data, response) = try result.get()
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TranscriptionError.remoteResponse
        }
        return object
    }

    private static func localExecutables(stateDirectory: URL) -> (server: URL?, cli: URL?) {
        let cliConfig = stateDirectory.appendingPathComponent("whisper-cli-path")
        let serverConfig = stateDirectory.appendingPathComponent("whisper-server-path")
        let hasCLIConfig = FileManager.default.fileExists(atPath: cliConfig.path)
        let hasServerConfig = FileManager.default.fileExists(atPath: serverConfig.path)
        let cli = configuredExecutable(cliConfig) ?? findExecutable("whisper-cli")
        let server: URL?
        if hasCLIConfig && !hasServerConfig {
            server = nil
        } else if hasServerConfig {
            server = configuredExecutable(serverConfig)
        } else {
            server = findExecutable("whisper-server")
        }
        return (server, cli)
    }

    private static func configuredExecutable(_ file: URL) -> URL? {
        guard let path = try? String(contentsOf: file, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private static func findExecutable(_ name: String) -> URL? {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return paths.map({ URL(fileURLWithPath: $0).appendingPathComponent(name) })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }

    fileprivate static func requestData(_ request: URLRequest) throws -> (Data, URLResponse) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<(Data, URLResponse), Error>!
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { result = .failure(error) }
            else if let data, let response { result = .success((data, response)) }
            else { result = .failure(TranscriptionError.remoteResponse) }
            semaphore.signal()
        }.resume()
        semaphore.wait()
        return try result.get()
    }

    private static func writeWAV(samples: [Float], sampleRate: Int, to url: URL) throws {
        guard sampleRate > 0, !samples.isEmpty else { throw TranscriptionError.invalidAudio }
        let outputCount = max(1, Int((Double(samples.count) * 16_000 / Double(sampleRate)).rounded()))
        var pcm = Data(capacity: outputCount * 2)
        for index in 0..<outputCount {
            let position = Double(index) * Double(sampleRate) / 16_000
            let left = min(Int(position), samples.count - 1)
            let right = min(left + 1, samples.count - 1)
            let fraction = Float(position - Double(left))
            let interpolated = samples[left] * (1 - fraction) + samples[right] * fraction
            let value = interpolated.isFinite ? max(-1, min(1, interpolated)) : 0
            var sample = Int16(value * 32767).littleEndian
            withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
        }
        var wav = Data("RIFF".utf8)
        wav.appendLE(UInt32(36 + pcm.count)); wav.append(Data("WAVEfmt ".utf8)); wav.appendLE(UInt32(16))
        wav.appendLE(UInt16(1)); wav.appendLE(UInt16(1)); wav.appendLE(UInt32(16_000))
        wav.appendLE(UInt32(32_000)); wav.appendLE(UInt16(2)); wav.appendLE(UInt16(16))
        wav.append(Data("data".utf8)); wav.appendLE(UInt32(pcm.count)); wav.append(pcm)
        try wav.write(to: url, options: .atomic)
    }
}

private final class LocalWhisperServer {
    struct Endpoint {
        let inferenceURL: URL
    }

    static let shared = LocalWhisperServer()
    private let lock = NSLock()
    private var running: (process: Process, executable: URL, model: URL, endpoint: Endpoint)?

    func start(executable: URL, model: URL) throws -> Endpoint {
        lock.lock()
        defer { lock.unlock() }
        if let running, running.executable == executable, running.model == model, running.process.isRunning {
            return running.endpoint
        }
        stopLocked()

        let port = try reservePort()
        let route = "/inference-\(UUID().uuidString.lowercased())"
        let endpoint = Endpoint(inferenceURL: URL(string: "http://127.0.0.1:\(port)\(route)")!)
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--host", "127.0.0.1", "--port", String(port), "-m", model.path,
                            "-bs", "1", "-bo", "1", "-nf", "-sns", "--inference-path", route]
        process.standardOutput = FileHandle.nullDevice
        let stderrHandle = openServerLogHandle()
        process.standardError = stderrHandle ?? FileHandle.nullDevice
        do {
            try process.run()
            try? stderrHandle?.close()
        } catch {
            try? stderrHandle?.close()
            throw LocalServerStartError.launch
        }

        let readinessURL = URL(string: "http://127.0.0.1:\(port)/")!
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard process.isRunning else {
                let status = process.terminationStatus
                throw LocalServerStartError.exited(status)
            }
            var request = URLRequest(url: readinessURL, timeoutInterval: 0.5)
            request.httpMethod = "GET"
            if let (_, response) = try? Transcriber.requestData(request), response is HTTPURLResponse {
                running = (process, executable, model, endpoint)
                return endpoint
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        terminate(process)
        throw LocalServerStartError.notReady
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopLocked()
    }

    private func stopLocked() {
        guard let running else { return }
        self.running = nil
        terminate(running.process)
    }

    private func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }

    private func openServerLogHandle() -> FileHandle? {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        let logURL = logsDir.appendingPathComponent("rage-dictation-whisper-server.log")
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: logURL.path, contents: nil) else { return nil }
        return try? FileHandle(forWritingTo: logURL)
    }

    private func reservePort() throws -> UInt16 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalServerStartError.portUnavailable }
        defer { Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bindStatus = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindStatus == 0 else { throw LocalServerStartError.portUnavailable }
        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameStatus = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &length)
            }
        }
        guard nameStatus == 0 else { throw LocalServerStartError.portUnavailable }
        return UInt16(bigEndian: bound.sin_port)
    }
}

private enum LocalServerStartError: Error {
    case portUnavailable, launch, exited(Int32), notReady
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var littleEndian = value.littleEndian
        Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
    }
}

public enum TranscriptionError: LocalizedError {
    case invalidModel(String), missingModel(String), missingExecutable(String), processFailed(Int)
    case remoteConfig(String), remoteResponse, remoteJob(String), localServerResponse, invalidAudio

    public var errorDescription: String? {
        switch self {
        case .invalidModel(let value): return "Invalid model name: \(value)"
        case .missingModel(let path): return "Whisper model is missing: \(path)"
        case .missingExecutable(let name): return "Install whisper.cpp. Missing executable: \(name)"
        case .processFailed(let status): return "whisper-cli exited with status \(status)"
        case .remoteConfig(let path): return "Cannot read host-media client config: \(path)"
        case .remoteResponse: return "Invalid response from host-media"
        case .remoteJob(let status): return "Host Whisper job \(status)"
        case .localServerResponse: return "Invalid response from local whisper-server"
        case .invalidAudio: return "Audio must contain samples and have a valid sample rate"
        }
    }
}
