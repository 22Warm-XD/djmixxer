import Foundation
import Testing
@testable import DJKit

/// Та же математика, что в HTDemucs.worker, но сеть загружается один раз, а песни приходят строчками.
private let server = #"""
import sys, hashlib, pathlib
import numpy as np, torch
from demucs.hf import load_safetensors_model
from demucs.apply import apply_model
weights = pathlib.Path(sys.argv[1])
with weights.open('rb') as f:
    if hashlib.file_digest(f, 'sha256').hexdigest() != sys.argv[2]:
        raise ValueError('HTDemucs: wrong checkpoint')
torch.set_num_threads(4)
device = 'mps' if torch.backends.mps.is_available() else 'cpu'
model = load_safetensors_model(weights).eval().to(device)
print('ready', flush=True)
for line in sys.stdin:
    try:
        source, target = line.rstrip('\n').split('\t')
        x = torch.from_numpy(np.fromfile(source, dtype='<f4').reshape(2, -1))
        with torch.inference_mode():
            ref = x.mean(0)
            mean, std = ref.mean(), ref.std() + 1.e-8
            out = apply_model(model, ((x - mean) / std)[None], shifts=0, split=True, overlap=0.25, device=device, progress=False, num_workers=0)
            v = out[0, model.sources.index('vocals')].cpu() * std + mean
            assert x.shape == v.shape and v.isfinite().all()
            np.rint(v.numpy().clip(-1, 1) * 32767).astype('<i2').tofile(target)
        del out, v, x
        if device == 'mps': torch.mps.empty_cache()
        print('ok', flush=True)
    except Exception as e:
        print('bad ' + repr(e)[:150].replace('\n', ' '), flush=True)
"""#

private final class Net: @unchecked Sendable {
    let job = Process(), to = Pipe(), from = Pipe(), dir: URL
    var rest = Data()
    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        job.executableURL = HTDemucs.python
        let vocal = HTDemucs.vocalAvailable
        guard let weights = vocal ? HTDemucs.vocalModel : HTDemucs.model, vocal || HTDemucs.available else {
            throw CocoaError(.fileNoSuchFile)
        }
        job.arguments = ["-I", "-B", "-c", server, weights.path, vocal ? HTDemucs.vocalDigest : HTDemucs.standardDigest]
        job.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "PYTORCH_ENABLE_MPS_FALLBACK": "1"]
        job.currentDirectoryURL = dir; job.standardInput = to; job.standardOutput = from; job.qualityOfService = .userInitiated
        try job.run()
    }
    func line() -> String? {
        while true {
            if let i = rest.firstIndex(of: 10) { let s = String(decoding: rest[..<i], as: UTF8.self); rest = Data(rest[(i + 1)...]); return s }
            let d = from.fileHandleForReading.availableData
            if d.isEmpty { return nil }
            rest += d
        }
    }
    func split(_ pcm: PCM) throws -> VoiceTrack? {
        let a = dir.appending(path: "in"), b = dir.appending(path: "out")
        try Data(bytesNoCopy: pcm.samples!, count: pcm.frames * 8, deallocator: .none).write(to: a)
        try to.fileHandleForWriting.write(contentsOf: Data("\(a.path)\t\(b.path)\n".utf8))
        guard line() == "ok" else { return nil }
        let d = try Data(contentsOf: b), v = VoiceTrack(frames: pcm.frames)
        guard d.count == pcm.frames * 4, let s = v.samples else { return nil }
        d.copyBytes(to: UnsafeMutableRawBufferPointer(start: s, count: d.count))
        return v
    }
    func stop() { try? to.fileHandleForWriting.close(); job.waitUntilExit(); try? FileManager.default.removeItem(at: dir) }
}
private actor Todo {
    var ids: [String], made = 0
    init(_ i: [String]) { ids = i }
    func next() -> String? { ids.isEmpty ? nil : ids.removeFirst() }
    func done() -> Int { made += 1; return made }
}

/// Быстрая подготовка: HTFAST=/папка LIST=номера WORKERS=2 LOG=файл. SAME=номер: только сверить с готовым.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HTFAST"] != nil)) func prepareVoicesFast() async throws {
    let e = ProcessInfo.processInfo.environment, store = Store(root: URL(filePath: e["HTFAST"]!)), start = Date.now
    try Data().write(to: URL(filePath: e["LOG"]!))
    let log = try FileHandle(forWritingTo: URL(filePath: e["LOG"]!))
    let say: @Sendable (String) -> Void = { log.write(Data(($0 + "\n").utf8)) }
    if let id = e["SAME"] {
        let p = try #require(ready(store, id)), net = try Net(); _ = net.line()
        let old = try #require(await store.split(p)).0, new = try #require(try net.split(try PCM.decode(p.file))); net.stop()
        var worst = 0; for i in 0..<old.frames * 2 { worst = max(worst, abs(Int(old.samples![i]) - Int(new.samples![i]))) }
        say("сверка: самое большое отличие \(worst) из 32767"); #expect(worst <= 40)
        return
    }
    let todo = Todo(try String(contentsOfFile: e["LIST"]!, encoding: .utf8).split(separator: "\n").map(String.init))
    await withTaskGroup(of: Void.self) { g in
        for w in 0..<(Int(e["WORKERS"] ?? "") ?? 2) {
            g.addTask(priority: .userInitiated) {
                guard let net = try? Net(), net.line() == "ready" else { say("сеть \(w) не запустилась"); return }
                defer { net.stop() }
                while let id = await todo.next() {
                    guard let p = ready(store, id) else { say("нет файла \(id)"); continue }
                    if store.voiceReady(p.track) { continue }
                    while sounding() { try? await Task.sleep(for: .seconds(5)) }
                    let t = Date.now
                    guard let pcm = try? PCM.decode(p.file), let v = try? net.split(pcm) else { say("не вышло \(id)"); if !net.job.isRunning { return }; continue }
                    let s = Date.now.timeIntervalSince(t)
                    store.keepHT(p, v, Voice.map(v, pcm), vocal: HTDemucs.vocalAvailable)
                    say(String(format: "%d: %@ сеть %.1f всего %.1f, прошло %.0f с", await todo.done(), id, s, Date.now.timeIntervalSince(t), Date.now.timeIntervalSince(start)))
                }
            }
        }
    }
    say("конец")
}
