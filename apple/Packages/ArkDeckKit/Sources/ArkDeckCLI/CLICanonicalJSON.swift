import ArkDeckCore
import Foundation

// CLI output and Runtime execution intent fingerprints use the same published JCS bytes.
typealias CLICanonicalJSON = PortableCanonicalJSON

/// Strict decoding of a caller-supplied JSON document (§5.3, §8.2).
///
/// `JSONDecoder` keeps the last of a repeated key and says nothing, so a
/// document with `{"target":"a","target":"b"}` silently loses one of them —
/// and which one is lost depends on the decoder, not on the document. I-JSON
/// forbids it, so this refuses it.
enum CLIStrictJSON {
  enum Failure: Error, Equatable {
    case byteOrderMark
    case notUTF8
    case malformed
    case duplicateKey(String)
  }

  static func decode(_ data: Data) throws -> JSONValue {
    guard !data.starts(with: [0xEF, 0xBB, 0xBF]) else { throw Failure.byteOrderMark }
    guard String(data: data, encoding: .utf8) != nil else { throw Failure.notUTF8 }
    do {
      return try StrictJSONDuplicateValidator.parseValue(data: data)
    } catch let error as StrictJSONError {
      switch error {
      case .duplicateMemberName(let path):
        throw Failure.duplicateKey(leafKey(from: path))
      case .malformed:
        throw Failure.malformed
      }
    } catch {
      throw Failure.malformed
    }
  }

  static func firstDuplicateKey(in text: String) -> String? {
    var validator = StrictJSONDuplicateValidator(data: Data(text.utf8))
    do {
      try validator.validate()
      return nil
    } catch StrictJSONError.duplicateMemberName(let path) {
      return leafKey(from: path)
    } catch {
      return nil
    }
  }

  private static func leafKey(from path: String) -> String {
    guard let dot = path.lastIndex(of: ".") else { return path }
    return String(path[path.index(after: dot)...])
  }
}
