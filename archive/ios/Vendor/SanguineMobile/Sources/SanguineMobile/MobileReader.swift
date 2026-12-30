import CSanguine
import Foundation

/// One local EPUB. Request and close can block. Run them off the main thread.
public final class MobileReader: @unchecked Sendable {
    public enum Failure: Error { case binding(Int32), replyTooLarge, closed }

    // The native handle has one reply slot. The lock covers both calls and close.
    private let lock = NSLock()
    private var handle: UInt64

    public init(path: String, fontPrefix: String) throws {
        let file = Array(path.utf8)
        let font = Array(fontPrefix.utf8)
        handle = sanguine_create(file, file.count, font, font.count)
        guard handle != 0 else { throw Failure.binding(blood_last_trap_code()) }
    }

    deinit { close() }

    public func close() {
        lock.withLock { closeLocked() }
    }

    private func closeLocked() {
        guard handle != 0 else { return }
        sanguine_close(handle)
        handle = 0
    }

    /// Returns the desk JSON reply, including recoverable `ok: false` results.
    /// A thrown error closes the reader. Reopen at the last confirmed position.
    public func request(_ json: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        guard handle != 0 else { throw Failure.closed }
        let count = json.withUnsafeBytes { bytes in
            sanguine_request(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard count > 0 && count <= 16 * 1024 * 1024 else {
            let failure: Failure = count == 0 ? .binding(blood_last_trap_code()) : .replyTooLarge
            closeLocked()
            throw failure
        }
        var reply = Data(count: Int(count))
        let copied = reply.withUnsafeMutableBytes { bytes in
            sanguine_copy(handle, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard copied == count else {
            let failure = Failure.binding(blood_last_trap_code())
            closeLocked()
            throw failure
        }
        return reply
    }
}
