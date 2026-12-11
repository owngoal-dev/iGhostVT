import Darwin
import Dispatch
import XPC

// Private/unsurfaced Darwin, XPC, and libproc symbols.

@_silgen_name("xpc_connection_get_audit_token")
func ighostvtXPCConnectionGetAuditToken(
    _ connection: xpc_connection_t,
    _ token: UnsafeMutablePointer<audit_token_t>,
)

@_silgen_name("xpc_copy_entitlement_for_token")
func ighostvtXPCCopyEntitlement(
    _ name: UnsafePointer<CChar>,
    _ token: UnsafeMutablePointer<audit_token_t>,
) -> xpc_object_t?

@_silgen_name("xpc_connection_create_mach_service")
func ighostvtCreateMachServiceListener(
    _ name: UnsafePointer<CChar>,
    _ targetQueue: DispatchQueue?,
    _ flags: UInt64,
) -> xpc_connection_t?

@_silgen_name("proc_pidpath")
func ighostvtProcPIDPath(
    _ pid: Int32,
    _ buffer: UnsafeMutableRawPointer,
    _ size: UInt32,
) -> Int32

@_silgen_name("proc_name")
func ighostvtProcName(
    _ pid: Int32,
    _ buffer: UnsafeMutableRawPointer,
    _ size: UInt32,
) -> Int32

@_silgen_name("proc_pidinfo")
func ighostvtProcPIDInfo(
    _ pid: Int32,
    _ flavor: Int32,
    _ argument: UInt64,
    _ buffer: UnsafeMutableRawPointer?,
    _ size: Int32,
) -> Int32

/// arm64 ABI of `struct proc_vnodepathinfo` (`sys/proc_info.h` is absent from the iOS SDK).
enum ProcVnodePathInfo {
    static let flavor: Int32 = 9 // PROC_PIDVNODEPATHINFO
    static let size = 2352
    static let currentDirectoryPathOffset = 152 // offsetof(..., pvi_cdir.vip_path)
    static let pathLength = 1024 // MAXPATHLEN
}

/// Used for `setsid`, `TIOCSCTTY`, and slave stdio setup that `posix_spawn` cannot express.
@_silgen_name("forkpty")
func ighostvtForkPTY(
    _ master: UnsafeMutablePointer<Int32>,
    _ name: UnsafeMutablePointer<CChar>?,
    _ termios: UnsafeMutableRawPointer?,
    _ winsize: UnsafeMutablePointer<winsize>?,
) -> pid_t

// Never redeclare `ioctl` via `@_silgen_name`: C-variadic args pass on the stack on arm64,
// whereas fixed-arity Swift shims pass them in registers. Always use `Darwin.ioctl`.

enum PrivateSystemConstant {
    static let machServiceListener: UInt64 = 1
}
