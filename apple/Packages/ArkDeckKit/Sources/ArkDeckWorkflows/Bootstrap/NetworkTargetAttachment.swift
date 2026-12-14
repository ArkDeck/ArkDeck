import ArkDeckCore
import Darwin
import Foundation

/// Identifies an established transport for the duration of one managed HDC
/// process. Never used as a board serial or as a USB/Loader relation.
package struct NetworkTargetAttachment: Equatable, Sendable {
  let connection: String

  static func observe(_ launch: HDCManagedProcessLaunch) -> [String: Self] {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(launch.pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
      info.pbi_start_tvsec == launch.startSeconds,
      info.pbi_start_tvusec == launch.startMicroseconds else { return [:] }
    let required = proc_pidinfo(launch.pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard required > 0 else { return [:] }
    let stride = MemoryLayout<proc_fdinfo>.stride
    var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(required) / stride + 32)
    let actual = descriptors.withUnsafeMutableBytes {
      proc_pidinfo(launch.pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }
    guard actual > 0, Int(actual) < descriptors.count * stride,
      Int(actual) % stride == 0 else { return [:] }
    var tokens: [String: Set<String>] = [:]
    for fd in descriptors.prefix(Int(actual) / stride)
    where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
      var socket = socket_fdinfo()
      let count = Int32(MemoryLayout<socket_fdinfo>.size)
      guard proc_pidfdinfo(launch.pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, count) == count
      else { continue }
      let s = socket.psi
      let tcp = s.soi_proto.pri_tcp
      guard s.soi_kind == SOCKINFO_TCP, s.soi_protocol == IPPROTO_TCP,
        s.soi_family == AF_INET, tcp.tcpsi_state == TSI_S_ESTABLISHED,
        s.soi_so != 0, s.soi_pcb != 0 else { continue }
      let ip = UInt32(bigEndian: tcp.tcpsi_ini.insi_faddr.ina_46.i46a_addr4.s_addr)
      let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport))
      let local = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport))
      guard ip != 0, port > 0, local > 0 else { continue }
      let key = "\(ip >> 24).\((ip >> 16) & 255).\((ip >> 8) & 255).\(ip & 255):\(port)"
      let material = "hdc-tcp/v1/\(launch.pid)/\(launch.startSeconds)/\(launch.startMicroseconds)/\(s.soi_so)/\(s.soi_pcb)/\(local)"
      // HDC duplicates a socket across event loops. Distinct sessions on
      // one endpoint are ambiguous, duplicated descriptors are not.
      tokens[key, default: []].insert(SHA256Hex.string(of: Data(material.utf8)))
    }
    return tokens.compactMapValues { ids in
      guard ids.count == 1, let id = ids.first else { return nil }
      return Self(connection: id)
    }
  }
}

protocol NetworkBootObserving: Sendable {
  func observeNetworkBoot(connectKey: String) async throws -> String
}
