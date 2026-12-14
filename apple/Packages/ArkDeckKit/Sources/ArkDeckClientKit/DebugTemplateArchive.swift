import ArkDeckCore
import Foundation

/// A template result belongs to the selected historical execution, even when
/// the device has been disconnected or adopted under a different binding.
public struct DebugTemplateArchive: Sendable, Equatable {
  public struct Preview: Sendable {
    public let exitStatus: String
    public let durationMilliseconds: Int
    public let output: String?
  }

  public let jobID: String
  public let template: DebugRuntimeCommandTemplate
  private let catalogDigest: String
  private let report: RuntimeArtifactPresentation
  private let output: RuntimeArtifactPresentation

  init?(job: RuntimeJobSummaryPresentation, detail: RuntimeJobDetailPresentation) {
    guard job.operationReference == DebugApplicationFacade.debugTemplateReference,
      job.state == "succeeded", !job.outcomeUnknown, job.executionMode == "execute",
      detail.jobID == job.id, let correlation = detail.correlation,
      correlation.jobID == job.id, correlation.sessionID == job.sessionID,
      correlation.targetID == job.targetID, correlation.operationReference == job.operationReference,
      let evidence = detail.evidence, evidence.terminalState == job.state,
      evidence.executionMode == job.executionMode,
      case .string(let id) = evidence.typedParameters?["templateId"],
      let template = DebugRuntimeCommandTemplate(rawValue: id)
    else { return nil }

    func published(_ name: String, role: String, mediaType: String, privacy: String)
      -> RuntimeArtifactPresentation?
    {
      let matches = detail.artifacts.filter { $0.name == name }
      guard matches.count == 1, let item = matches.first,
        item.sourceOperation == job.operationReference, item.status == "published",
        item.role == role, item.mediaType == mediaType, item.privacy == privacy
      else { return nil }
      return item
    }
    guard let report = published(
      "template-report.json", role: "derived", mediaType: "application/json", privacy: "standard"),
      let output = published(
        "template-output.txt", role: "raw", mediaType: "text/plain", privacy: "sensitive"),
      report.id != output.id
    else { return nil }
    jobID = job.id
    self.template = template
    catalogDigest = evidence.catalogDigest
    self.report = report
    self.output = output
  }

  /// The standard report is safe to show on navigation. Read raw bytes only
  /// after a separate opt-in, using the same owner, chunk and SHA checks.
  public func preview(
    using reader: any RuntimeJobDetailApplicationProviding, includeSensitiveOutput: Bool
  ) async -> Preview? {
    guard case .loaded(let bytes) = await reader.readArtifact(
      jobID: jobID, artifact: report, maximumBytes: 64 * 1_024, allowSensitive: false),
      let facts = try? JSONDecoder().decode([String: String].self, from: bytes),
      facts["artifact"] == report.name, facts["jobId"] == jobID,
      facts["operation"] == report.sourceOperation, facts["catalogDigest"] == catalogDigest,
      facts["templateId"] == template.rawValue, facts["stdoutTruncated"] == "false",
      facts["stdoutByteCount"] == String(output.byteCount),
      let status = facts["exitStatus"], status == "0",
      let duration = facts["durationMilliseconds"].flatMap(Int.init), duration >= 0,
      !Task.isCancelled
    else { return nil }
    var text: String?
    if includeSensitiveOutput {
      guard case .loaded(let raw) = await reader.readArtifact(
        jobID: jobID, artifact: output, maximumBytes: template.outputByteBudget, allowSensitive: true),
        let decoded = String(data: raw, encoding: .utf8)
      else { return nil }
      text = decoded
    }
    return Preview(exitStatus: status, durationMilliseconds: duration, output: text)
  }
}
