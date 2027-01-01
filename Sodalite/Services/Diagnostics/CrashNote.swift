import Foundation
import MachO

/// Writes why the app died into a file, which the next launch moves into the diagnostic log.
///
/// The persistent log stops at the last line before a crash and says nothing about the crash itself. Apple's
/// own report reaches us only from a device that shares its analytics, and days later. Armed only while the
/// persistent log is on, so nobody else gets a signal handler.
///
/// Not covered: the system ending the app for its memory, or for a main thread that hung too long. Both are a
/// SIGKILL, which no handler sees. On tvOS a stack overflow is missing too, because `sigaltstack` is
/// unavailable there and the handler has no stack left to run on.
///
/// Apple's report is still written: the handler puts the default action back and lets the crash happen.
nonisolated enum CrashNote {

    static let signals: [Int32] = [SIGABRT, SIGILL, SIGTRAP, SIGSEGV, SIGBUS, SIGFPE]
    private static let maxFrames: Int32 = 128

    // Everything the handler touches is set up before it is installed, because a signal handler may not
    // allocate or take a lock.
    nonisolated(unsafe) fileprivate static var descriptor: Int32 = -1
    nonisolated(unsafe) fileprivate static var frames: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
    nonisolated(unsafe) private static var exceptionNoted = false
    nonisolated(unsafe) private static var hasSpareStack = false

    static var fileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("sodalite-crash.txt")
    }

    /// The lines the last run left, and the file is gone. Call before `arm`.
    static func takeLines(at url: URL? = fileURL) -> [String] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        try? FileManager.default.removeItem(at: url)
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        // The header alone means the run ended without a crash the handler saw.
        return lines.count > 1 ? lines : []
    }

    /// On the main thread, so its stack overflow gets the spare stack (not on tvOS).
    static func arm(at url: URL? = fileURL, header: String) {
        guard descriptor < 0, let url else { return }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return }
        // The load address turns the addresses below into source lines with the build's dSYM.
        let base = UInt(bitPattern: _dyld_get_image_header(0))
        write("\(header) | load address 0x\(String(base, radix: 16))\n", to: fd)
        if frames == nil {
            let buffer = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: Int(maxFrames))
            buffer.initialize(repeating: nil, count: Int(maxFrames))
            frames = buffer
        }
        descriptor = fd

        #if !os(tvOS)
        if !hasSpareStack {
            hasSpareStack = true
            let stackSize = 64 * 1024
            var stack = stack_t(ss_sp: UnsafeMutableRawPointer.allocate(byteCount: stackSize, alignment: 16),
                                ss_size: stackSize, ss_flags: 0)
            sigaltstack(&stack, nil)
        }
        #endif

        NSSetUncaughtExceptionHandler { exception in
            CrashNote.note(exception)
        }
        for signal in signals {
            var action = sigaction()
            action.__sigaction_u.__sa_sigaction = { CrashNote.handle($0, context: $2) }
            action.sa_flags = Int32(SA_ONSTACK) | Int32(SA_SIGINFO)
            sigemptyset(&action.sa_mask)
            sigaction(signal, &action, nil)
        }
    }

    /// The log was switched off, or its files were wiped: the handlers go, and so does the empty note.
    static func disarm(at url: URL? = fileURL) {
        guard descriptor >= 0 else { return }
        for signal in signals { Darwin.signal(signal, SIG_DFL) }
        NSSetUncaughtExceptionHandler(nil)
        close(descriptor)
        descriptor = -1
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    /// An Objective-C exception nobody caught. It ends in SIGABRT, whose stack says only that it was thrown.
    private static func note(_ exception: NSException) {
        guard descriptor >= 0 else { return }
        exceptionNoted = true
        write("exception \(exception.name.rawValue): \(exception.reason ?? "no reason")\n", to: descriptor)
        for line in exception.callStackSymbols { write(line + "\n", to: descriptor) }
    }

    private static func write(_ text: String, to fd: Int32) {
        var text = text
        text.withUTF8 { _ = Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    /// No Swift string, no allocation. The one call that is not async-signal-safe is `backtrace_symbols_fd`,
    /// which asks dyld for names, so it comes last, after everything needed to symbolicate is on disk.
    private static func handle(_ signal: Int32, context: UnsafeMutableRawPointer?) {
        // First, and not through SA_RESETHAND: Darwin ignores that flag for SIGILL and SIGTRAP, and a Swift
        // trap then came back here forever (tried on a Mac, 2027-01-01).
        Darwin.signal(signal, SIG_DFL)
        let fd = descriptor
        if fd >= 0, let frames {
            put("signal ", to: fd)
            var digits: (UInt8, UInt8, UInt8) = (UInt8(48 + signal / 10 % 10), UInt8(48 + signal % 10), 10)
            withUnsafeBytes(of: &digits) { _ = Darwin.write(fd, $0.baseAddress, 3) }
            // The stack below starts at the caller's return address, so the crashing instruction is written
            // on its own, with the return address it had in hand.
            #if arch(arm64)
            if let machine = context?.assumingMemoryBound(to: ucontext_t.self).pointee.uc_mcontext {
                put("pc ", to: fd)
                putHex(UInt(machine.pointee.__ss.__pc), to: fd)
                put("lr ", to: fd)
                putHex(UInt(machine.pointee.__ss.__lr), to: fd)
            }
            #endif
            if !exceptionNoted {
                let count = backtrace(frames, maxFrames)
                for i in 0..<Int(count) { putHex(UInt(bitPattern: frames[i]), to: fd) }
                fsync(fd)
                backtrace_symbols_fd(frames, count, fd)
            }
            fsync(fd)
        }
        // The default action is back, so returning is enough: a trap or a bad access happens
        // again at the same instruction, and abort() raises its signal a second time by itself. Raising it
        // here would put this handler into Apple's report instead of the crash.
    }

    private static func putHex(_ value: UInt, to fd: Int32) {
        put("0x", to: fd)
        for shift in stride(from: 60, through: 0, by: -4) {
            let nibble = UInt8(truncatingIfNeeded: value >> UInt(shift)) & 0xF
            var digit = nibble < 10 ? 48 + nibble : 87 + nibble
            _ = Darwin.write(fd, &digit, 1)
        }
        put("\n", to: fd)
    }

    private static func put(_ text: StaticString, to fd: Int32) {
        _ = Darwin.write(fd, text.utf8Start, text.utf8CodeUnitCount)
    }
}
