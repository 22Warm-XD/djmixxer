import Foundation

/// Нейросеть HTDemucs для голоса. Лежит отдельно от исходников, рядом с песнями: папку проекта можно двигать.
/// Нет папки или что-то сломалось: работает системное разделение. `DJ_HT=0` выключает её для проверок.
enum HTDemucs {
    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "djmixxer/htdemucs")
    static let python = home.appending(path: "python/bin/python"), model = home.appending(path: "955717e8.safetensors")
    private static let enabled = ProcessInfo.processInfo.environment["DJ_HT"] != "0"
        && FileManager.default.isExecutableFile(atPath: python.path)
    static let available = enabled && FileManager.default.isReadableFile(atPath: model.path)

    // В официальном htdemucs_ft.yaml у выхода vocals ненулевой вес только у 04573f0d.
    // Достаточно одного прохода. Используем только уже имеющийся файл, без загрузки из сети.
    static let standardDigest = "d9fa14133cfcc034a6758923bb3a8ca9f8dfd0b582134643bbf83f72c17576dd"
    static let vocalDigest = "68854b0d7c2b3274723b5761f6fd9f5aec5f1bcd3f0de7c1669546fdb7871b7c"
    static func localVocalModel(home: URL, hub: URL) -> URL? {
        let local = home.appending(path: "04573f0d.safetensors")
        let cached = hub.appending(path: "models--adefossez--HTDemucs-ft/blobs/\(vocalDigest)")
        return [local, cached].first {
            let file = $0.resolvingSymlinksInPath()
            return FileManager.default.isReadableFile(atPath: file.path)
                && (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }
    static let vocalModel = localVocalModel(home: home, hub: FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".cache/huggingface/hub"))
    static let vocalAvailable = enabled && ProcessInfo.processInfo.environment["DJ_HT_FT"] != "0" && vocalModel != nil
    static let standardFolder = "voices-htdemucs-955717e8-v1"
    static let vocalFolder = "voices-htdemucs-04573f0d-v1"
    static let worker = #"""
import sys, hashlib, pathlib, time, ctypes
import numpy as np, torch
from demucs.hf import load_safetensors_model
from demucs.apply import apply_model
weights, source, target = map(pathlib.Path, sys.argv[1:4])
expected = {'standard': '\#(standardDigest)',
            'vocal': '\#(vocalDigest)'}[sys.argv[4]]
with weights.open('rb') as f:
    if hashlib.file_digest(f, 'sha256').hexdigest() != expected:
        raise ValueError('HTDemucs: wrong checkpoint')
torch.set_num_threads(4)
device = 'mps' if torch.backends.mps.is_available() else 'cpu'
model = load_safetensors_model(weights).eval().to(device)
# За маком кто-то есть: после каждого куска песни отдаём видеокарту экрану, а пока двигают мышь или листают, ждём до секунды.
# Никого нет: считаем без остановок. На сам голос паузы не влияют.
try:
    idle = ctypes.CDLL('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices').CGEventSourceSecondsSinceLastEventType
    idle.restype, idle.argtypes = ctypes.c_double, [ctypes.c_int32, ctypes.c_uint32]
    away = lambda: idle(0, 0xFFFFFFFF)
except Exception:
    away = lambda: 1.
def ease(*_):
    if away() > 30: return
    if device == 'mps': torch.mps.synchronize()
    time.sleep(0.15)
    for _ in range(17):
        if away() > 0.5: break
        time.sleep(0.05)
model.register_forward_hook(ease)
x = torch.from_numpy(np.fromfile(source, dtype='<f4').reshape(2, -1))
with torch.inference_mode():
    ref = x.mean(0)
    mean, std = ref.mean(), ref.std() + 1.e-8
    out = apply_model(model, ((x - mean) / std)[None], shifts=0, split=True,
                      overlap=0.25, device=device, progress=False, num_workers=0)
    v = out[0, model.sources.index('vocals')].cpu() * std + mean
    if x.shape != v.shape or not v.isfinite().all():
        raise ValueError('HTDemucs: invalid output')
    np.rint(v.numpy().clip(-1, 1) * 32767).astype('<i2').tofile(target)
"""#

    /// Только один процесс на GPU. Пока очередь занята, отменённая дека может уйти сразу.
    private actor Gate {
        var busy = false
        func acquire() -> Bool { if busy { return false }; busy = true; return true }
        func release() { busy = false }
    }
    private static let gate = Gate()
    static func serial<T: Sendable>(stop: @Sendable () -> Bool = { false }, _ work: @Sendable () async -> T?) async -> T? {
        while !(await gate.acquire()) {
            guard !stop() else { return nil }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return nil }
        }
        let result = Task.isCancelled || stop() ? nil : await work()
        await gate.release()
        return result
    }

    /// Вход и выход стерео, сначала левый канал. Никаких имён песен или данных аккаунта.
    /// `stop`: расчёт пора бросить, например заиграла музыка.
    static func separate(_ pcm: PCM, vocal: Bool = false, stop: @Sendable () -> Bool = { false }) async -> VoiceTrack? {
        guard vocal ? vocalAvailable : available,
              let weights = vocal ? vocalModel : model, let src = pcm.samples, pcm.frames > 0,
              pcm.frames <= Int(mixRate * 900), !Task.isCancelled else { return nil }
        let fm = FileManager.default, dir = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let input = dir.appending(path: "input.bin"), output = dir.appending(path: "output.bin")
        let job = Process()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: dir) }
            try Data(bytesNoCopy: src, count: pcm.frames * 8, deallocator: .none).write(to: input)
            try Task.checkCancellation()
            job.executableURL = python
            job.arguments = ["-I", "-B", "-c", worker, weights.path, input.path, output.path, vocal ? "vocal" : "standard"]
            job.environment = ["HOME": fm.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin",
                               "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "PYTORCH_ENABLE_MPS_FALLBACK": "1"]
            job.currentDirectoryURL = dir
            job.standardInput = FileHandle.nullDevice
            job.qualityOfService = .utility
            // Пока ждали очередь, декодировали песню или писали PCM, музыка могла начаться.
            guard !Task.isCancelled, !stop() else { return nil }
            try job.run()
            let deadline = ContinuousClock.now + .seconds(max(90, pcm.frames / 44100))
            while job.isRunning {
                if Task.isCancelled || stop() || ContinuousClock.now > deadline {
                    job.terminate()
                    for _ in 0..<20 where job.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
                    if job.isRunning { kill(job.processIdentifier, SIGKILL) }
                    job.waitUntilExit()
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
            guard job.terminationStatus == 0, !Task.isCancelled else { return nil }
            let bytes = try Data(contentsOf: output, options: .mappedIfSafe)
            guard bytes.count == pcm.frames * 4 else { return nil }
            let v = VoiceTrack(frames: pcm.frames)
            guard let samples = v.samples else { return nil }
            bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples, count: bytes.count))
            return v
        } catch { return nil }
    }
}
