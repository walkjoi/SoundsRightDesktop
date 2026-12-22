import XCTest
@testable import SoundsRight

/// The helper's lifecycle, against a shell script speaking the same protocol.
/// What matters is that nothing outlives its use: no process, no waiting caller.
final class KokoroTTSServiceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KokoroTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private var modelFolder: URL { folder.appendingPathComponent("Voice") }

    private var cacheFolder: URL { folder.appendingPathComponent("Caches") }

    private func markInstalled() throws {
        try Data().write(to: modelFolder.appendingPathComponent(VoiceModelStore.installedMarkerName))
    }

    private func service(script: String, idleTimeout: TimeInterval = 60) throws -> KokoroTTSService {
        let url = folder.appendingPathComponent("helper")
        try "#!/bin/bash\n\(script)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return KokoroTTSService(modelDirectory: modelFolder, helperURL: url, systemCaches: [cacheFolder], idleTimeout: idleTimeout)
    }

    /// Answers every request, echoing its id.
    private let answering = """
    while read -r line; do
      id=$(echo "$line" | sed -E 's/.*"id":([0-9]+).*/\\1/')
      echo "{\\"id\\":$id,\\"audio\\":\\"AAEC\\",\\"phonemes\\":\\"x\\",\\"timings\\":[{\\"time\\":0,\\"duration\\":1}]}"
    done
    """

    private func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    private func assertExits(_ pid: Int32, within seconds: TimeInterval = 3, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while isAlive(pid), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(isAlive(pid), "helper is still running", line: line)
    }

    func testReusesOneHelperAndEndsItOnShutdown() async throws {
        try markInstalled()
        let service = try service(script: answering)
        let audio = try await service.synthesize(text: "hello", voice: .bella, rate: .normal)
        XCTAssertEqual(audio.data, Data([0, 1, 2]))
        XCTAssertEqual(audio.wordBoundaries.map(\.text), ["hello"])
        let first = await service.helperProcessID
        _ = try await service.phonemes(for: "again")
        let second = await service.helperProcessID
        XCTAssertEqual(first, second)
        await service.shutdown()
        try await assertExits(XCTUnwrap(first))
    }

    func testIdleHelperExits() async throws {
        try markInstalled()
        let service = try service(script: answering, idleTimeout: 0.2)
        _ = try await service.phonemes(for: "hello")
        let running = await service.helperProcessID
        try await assertExits(XCTUnwrap(running))
        let after = await service.helperProcessID
        XCTAssertNil(after)
        // And the next lookup simply starts another.
        _ = try await service.phonemes(for: "hello")
        await service.shutdown()
    }

    func testCrashFailsTheCallerAndTheNextCallRecovers() async throws {
        try markInstalled()
        let flag = folder.appendingPathComponent("crashed").path
        let service = try service(script: "if [ ! -e '\(flag)' ]; then touch '\(flag)'; read -r line; exit 1; fi\n" + answering)
        do {
            _ = try await service.phonemes(for: "hello")
            XCTFail("expected an error")
        } catch {}
        let phonemes = try await service.phonemes(for: "hello")
        XCTAssertEqual(phonemes, "x")
        await service.shutdown()
    }

    func testCancelledCallReturnsWithoutAReply() async throws {
        try markInstalled()
        let service = try service(script: "while read -r line; do :; done")
        let call = Task { try await service.synthesize(text: "hello", voice: .bella, rate: .normal) }
        try await Task.sleep(nanoseconds: 200_000_000)
        call.cancel()
        let result = await call.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        let pid = await service.helperProcessID
        await service.shutdown()
        try await assertExits(XCTUnwrap(pid))
    }

    func testRemovalEndsTheHelperAndDeletesEverything() async throws {
        try markInstalled()
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        let service = try service(script: answering)
        _ = try await service.phonemes(for: "hello")
        let pid = await service.helperProcessID
        try await service.uninstall()
        try await assertExits(XCTUnwrap(pid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: modelFolder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheFolder.path))
        let installed = await service.isInstalled
        XCTAssertFalse(installed)
    }

    func testRemovalStopsARunningDownload() async throws {
        let service = try service(script: "while read -r line; do :; done")
        let install = Task { try await service.install() }
        try await Task.sleep(nanoseconds: 200_000_000)
        try await service.uninstall()
        let result = await install.result
        XCTAssertThrowsError(try result.get())
        let pid = await service.helperProcessID
        XCTAssertNil(pid)
    }

    func testNothingStartsWithoutTheModel() async throws {
        let service = try service(script: answering)
        do {
            _ = try await service.synthesize(text: "hello", voice: .bella, rate: .normal)
            XCTFail("expected an error")
        } catch {}
        let pid = await service.helperProcessID
        XCTAssertNil(pid)
    }
}
