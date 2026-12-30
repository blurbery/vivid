#if os(iOS) || os(tvOS)
import Darwin
import Foundation

/// Reads where the main thread is, for the freeze watchdog, without ever
/// running code while it is stopped.
///
/// The usual way is to suspend the thread and walk its stack. If the main
/// thread then holds the memory allocator's, dyld's or the Swift runtime's
/// lock, anything the walker needs that takes the same lock waits forever and
/// the app never recovers. Here the thread is stopped only inside one kernel
/// call, which copies its registers and always restarts it before returning.
/// The stack is read while the thread may be running again. A stack that changes halfway gives a wrong or short list of
/// frames, never a crash: every read goes through the kernel, which returns
/// an error for a bad address.
///
/// Taking a sample doesn't allocate and doesn't look anything up. The main
/// thread may be stuck holding a lock either needs, and a blocked watchdog
/// would mistake the wait for the app being suspended and lose the freeze.
/// `AppHealthFreezeBuilder` turns the addresses into image names later, on
/// another queue.
///
/// Not thread-safe: the watchdog uses it only on its own queue.
final class MainThreadStackSampler {
    /// The main thread's port and the bounds of its stack.
    struct Target: Equatable, Sendable {
        let port: thread_act_t
        let stackBottom: UInt
        let stackTop: UInt

        /// The calling thread, which has to be asked for from that thread.
        static func current() -> Target {
            let thread = pthread_self()
            // The highest address: stacks grow down from here.
            let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
            return Target(
                port: pthread_mach_thread_np(thread),
                stackBottom: top - UInt(pthread_get_stacksize_np(thread)),
                stackTop: top)
        }

        /// The main thread, or nil when called from any other.
        static func main() -> Target? {
            pthread_main_np() == 1 ? current() : nil
        }
    }

    /// One look at the thread, as raw addresses. Addresses are only
    /// meaningful in this process and never leave it.
    struct RawSample: Equatable, Sendable {
        /// Uptime when it was taken, in nanoseconds.
        let takenAt: UInt64
        /// How long the main thread had been silent by then.
        let stalledMs: Int
        /// The link register: the caller, when the thread is in a function
        /// that keeps no frame of its own, such as a system call. Otherwise
        /// usually left over from an earlier call.
        let linkRegister: UInt
        /// Where the thread was, then each return address, innermost first.
        let addresses: [UInt]
        /// Whether the stack was deeper than `maxFrames`.
        let isCutShort: Bool
    }

    static let maxSamples = 4
    static let maxFrames = 1_024
    /// Stack bytes read at a time. Small enough for the kernel to copy
    /// straight across rather than remapping the thread's stack pages.
    private static let windowSize = 16 * 1_024

    struct Registers {
        let pc: UInt
        let lr: UInt
        let fp: UInt
    }

    private struct Header {
        var takenAt: UInt64 = 0
        var stalledMs = 0
        var linkRegister: UInt = 0
        var count = 0
        var isCutShort = false
    }

    private let window = UnsafeMutableRawPointer.allocate(byteCount: windowSize, alignment: 16)
    private let addresses = UnsafeMutablePointer<UInt>.allocate(capacity: maxSamples * maxFrames)
    private let headers = UnsafeMutablePointer<Header>.allocate(capacity: maxSamples)
    private let addressMask = MainThreadStackSampler.addressMask()
    private(set) var count = 0

    init() {
        window.initializeMemory(as: UInt8.self, repeating: 0, count: Self.windowSize)
        addresses.initialize(repeating: 0, count: Self.maxSamples * Self.maxFrames)
        headers.initialize(repeating: Header(), count: Self.maxSamples)
    }

    deinit {
        window.deallocate()
        addresses.deallocate()
        headers.deallocate()
    }

    func reset() { count = 0 }

    /// The samples taken since the last `reset()`. Allocates, so call it once
    /// the freeze is over or the exit marker is safely written.
    func samples() -> [RawSample] {
        (0..<count).map { index in
            let header = headers[index]
            return RawSample(
                takenAt: header.takenAt, stalledMs: header.stalledMs, linkRegister: header.linkRegister,
                addresses: Array(UnsafeBufferPointer(start: addresses + index * Self.maxFrames, count: header.count)),
                isCutShort: header.isCutShort)
        }
    }

    /// Takes one more sample, up to `maxSamples`. Returns whether it did.
    @discardableResult
    func sample(_ target: Target, takenAt: UInt64, stalledMs: Int) -> Bool {
        guard count < Self.maxSamples, let registers = Self.registers(of: target.port) else { return false }
        record(registers, target: target, takenAt: takenAt, stalledMs: stalledMs)
        return true
    }

    /// Dates the last sample by when it was done, so one the main thread
    /// answered during counts as after the freeze.
    func dateLastSample(_ time: UInt64) {
        if count > 0 { headers[count - 1].takenAt = time }
    }

    /// Follows the stack those registers point at into the next free slot.
    /// Separate from reading them so tests can supply a damaged stack.
    func record(_ registers: Registers, target: Target, takenAt: UInt64, stalledMs: Int) {
        guard count < Self.maxSamples else { return }
        let slot = addresses + count * Self.maxFrames
        var header = Header(takenAt: takenAt, stalledMs: stalledMs)
        header.linkRegister = registers.lr & addressMask
        slot[0] = registers.pc & addressMask
        header.count = 1
        walk(from: registers.fp & addressMask, target: target, into: slot, header: &header)
        headers[count] = header
        count += 1
    }

    /// Follows the chain of frame records, each holding the caller's record
    /// and the return address. Records must be aligned, inside the stack and
    /// each above the last, so a corrupt chain ends instead of looping.
    private func walk(from first: UInt, target: Target, into slot: UnsafeMutablePointer<UInt>, header: inout Header) {
        let recordSize = UInt(2 * MemoryLayout<UInt>.size)
        guard target.stackTop > target.stackBottom, target.stackTop - target.stackBottom >= recordSize else { return }
        var record = first
        var windowStart: UInt = 0
        var windowEnd: UInt = 0
        while record >= target.stackBottom, record <= target.stackTop - recordSize,
              record % UInt(MemoryLayout<UInt>.alignment) == 0 {
            guard header.count < Self.maxFrames else {
                header.isCutShort = true
                return
            }
            if record < windowStart || record + recordSize > windowEnd {
                let length = min(UInt(Self.windowSize), target.stackTop - record)
                var copied: vm_size_t = 0
                guard vm_read_overwrite(
                    mach_task_self_, vm_address_t(record), vm_size_t(length),
                    vm_address_t(UInt(bitPattern: window)), &copied) == KERN_SUCCESS,
                    copied >= vm_size_t(recordSize) else { return }
                windowStart = record
                windowEnd = record + UInt(copied)
            }
            let offset = Int(record - windowStart)
            let caller = window.load(fromByteOffset: offset, as: UInt.self) & addressMask
            let returnAddress = window.load(fromByteOffset: offset + MemoryLayout<UInt>.size, as: UInt.self) & addressMask
            guard returnAddress != 0 else { return }
            slot[header.count] = returnAddress
            header.count += 1
            guard caller > record else { return }
            record = caller
        }
    }

    private static func registers(of port: thread_act_t) -> Registers? {
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) {
                thread_get_state(port, ARM_THREAD_STATE64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Registers(pc: UInt(state.__pc), lr: UInt(state.__lr), fp: UInt(state.__fp))
        #else
        return nil
        #endif
    }

    /// Keeps the bits a real address uses. System libraries sign the return
    /// addresses they save, and Swift marks an async frame in the saved frame
    /// pointer, both in the bits above.
    static func addressMask() -> UInt {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let highest = UInt(info.max_address)
        // 47 bits is the most any Apple platform gives a process.
        guard result == KERN_SUCCESS, highest > 0, highest < 1 << 47 else { return (1 << 47) - 1 }
        return (1 << (UInt.bitWidth - highest.leadingZeroBitCount)) - 1
    }
}
#endif
