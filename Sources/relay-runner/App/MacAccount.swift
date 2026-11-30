import Darwin
import Foundation

/// The macOS account Relay Runner runs as. Remote Login, the Tailscale
/// installer, Keep Awake's power helper, and the Accessibility and Input
/// Monitoring switches all need an administrator's name and password, so a
/// standard account is told so before it starts any of them.
enum MacAccount {
    /// The `admin` group every macOS administrator belongs to.
    static let adminGroupID: gid_t = 80

    /// Read once: a membership change needs a new login anyway. An unreadable
    /// account counts as an administrator, so no warning is shown wrongly.
    static let isAdministrator: Bool = isMember(uid: getuid(), ofGroup: adminGroupID) ?? true

    /// Nil when the account or its groups can't be read.
    static func isMember(uid: uid_t, ofGroup gid: gid_t) -> Bool? {
        guard let entry = getpwuid(uid) else { return nil }
        var count: Int32 = 128
        var groups = [Int32](repeating: 0, count: Int(count))
        guard getgrouplist(entry.pointee.pw_name, Int32(bitPattern: entry.pointee.pw_gid), &groups, &count) == 0 else {
            return nil
        }
        return groups.prefix(Int(count)).contains(Int32(bitPattern: gid))
    }
}
