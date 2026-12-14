import ArkDeckCore
import Foundation

/// A choice is created only from a live Runtime observation. The view cannot
/// construct a target from a typed address or a previously saved selection.
public struct DeviceConnectionChoice: Hashable, Sendable {
  let candidate: String
  let observationID: String
  let generation: String

  init?(candidate: DeviceCandidatePresentation, observationID: String?, generation: String) {
    guard candidate.isAuthorized, !candidate.isAdopted,
      (1...1024).contains(candidate.connectKey.utf8.count),
      candidate.connectKey.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      let observationID, observationID.hasPrefix("obs-"),
      UUID(uuidString: String(observationID.dropFirst(4))) != nil,
      let number = Int64(generation), number > 0, String(number) == generation
    else { return nil }
    self.candidate = candidate.connectKey
    self.observationID = observationID
    self.generation = generation
  }

  public func confirm() async -> Bool {
    let response = await RuntimeXPCRequestTransport.request(method: "target.adopt", params: [
      "candidate": .string(candidate), "observationId": .string(observationID),
      "observationGeneration": .string(generation),
    ])
    guard case .success(let data) = response else { return false }
    return matchesReceipt(data)
  }

  func matchesReceipt(_ data: Data) -> Bool {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      object["ok"] as? Bool == true,
      let result = object["result"] as? [String: Any],
      result["outcome"] as? String == "adopted",
      result["observationId"] as? String == observationID,
      result["snapshotGeneration"] as? String == generation,
      let target = result["targetId"] as? String, !target.isEmpty,
      let revision = result["bindingRevision"] as? Int, revision > 0
    else { return false }
    return true
  }
}
