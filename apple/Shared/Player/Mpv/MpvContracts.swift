// Astra's own mpv player core: shared contracts and value decoding.
// Written for Astra from a functional specification; no third-party code.

import Foundation
import Libmpv

/// Receives what the mpv core observes. Every call arrives on the main thread.
protocol MpvPlayerDelegate: AnyObject {
  func onPropertyChange(name: String, value: Any?, sourceId: Int64?)
  func onEvent(name: String, data: [String: Any]?)
}

/// Errors the core hands back through async completions.
enum MpvCoreError {
  static let domain = "mpv"

  static func status(_ code: Int32) -> NSError {
    let text = mpv_error_string(code).map { String(cString: $0) } ?? "mpv error \(code)"
    return NSError(domain: domain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: text])
  }

  static var notRunning: NSError {
    NSError(
      domain: domain, code: -1000,
      userInfo: [NSLocalizedDescriptionKey: "The player is not initialized or has been disposed."])
  }

  static var disposed: NSError {
    NSError(domain: domain, code: -1001, userInfo: [NSLocalizedDescriptionKey: "Player disposed"])
  }
}

/// Logging that costs nothing in Release unless it's an error.
enum MpvLog {
  #if DEBUG
    static let verbose = true
  #else
    static let verbose = false
  #endif

  static func debug(_ message: @autoclosure () -> String) {
    guard verbose else { return }
    print("[AstraPlayer] \(message())")
  }

  static func error(_ message: @autoclosure () -> String) {
    print("[AstraPlayer] error: \(message())")
  }
}

/// Small string helpers shared by the core.
enum MpvText {
  /// mpv's idea of "on": 1, true, yes, on (any case).
  static func isTruthy(_ value: String) -> Bool {
    switch value.trimmingCharacters(in: .whitespaces).lowercased() {
    case "1", "true", "yes", "on": return true
    default: return false
    }
  }

  /// mpv doesn't promise UTF-8 (paths, tags, log lines); fall back to Latin-1
  /// instead of losing the text.
  static func string(_ pointer: UnsafePointer<CChar>?) -> String? {
    guard let pointer else { return nil }
    let length = strlen(pointer)
    let bytes = UnsafeRawBufferPointer(start: pointer, count: length)
    if let text = String(bytes: bytes, encoding: .utf8) { return text }
    return String(bytes: bytes, encoding: .isoLatin1)
  }
}

/// Turns mpv values into plain Swift values, with hard limits so a hostile or
/// broken file can't make one conversion eat unbounded memory.
struct MpvValueReader {
  static let maxDepth = 32
  static let maxEntries = 4096
  static let maxPayloadBytes = 16 * 1024 * 1024
  static let maxImageSide: Int64 = 16384
  static let maxImagePixels: Int64 = 64 * 1024 * 1024

  private var entries = 0
  private var payload = 0

  /// The value carried by a property-change event.
  static func value(format: mpv_format, data: UnsafeMutableRawPointer?) -> Any? {
    guard let data else { return nil }
    switch format {
    case MPV_FORMAT_DOUBLE: return data.load(as: Double.self)
    case MPV_FORMAT_INT64: return data.load(as: Int64.self)
    case MPV_FORMAT_FLAG: return data.load(as: Int32.self) != 0
    case MPV_FORMAT_STRING:
      let pointer = data.load(as: UnsafePointer<CChar>?.self)
      return MpvText.string(pointer)
    case MPV_FORMAT_NODE:
      var reader = MpvValueReader()
      return reader.read(data.assumingMemoryBound(to: mpv_node.self).pointee, depth: 0)
    default: return nil
    }
  }

  static func node(_ node: mpv_node) -> Any? {
    var reader = MpvValueReader()
    return reader.read(node, depth: 0)
  }

  private mutating func read(_ node: mpv_node, depth: Int) -> Any? {
    guard depth <= Self.maxDepth else { return nil }
    entries += 1
    guard entries <= Self.maxEntries else { return nil }
    switch node.format {
    case MPV_FORMAT_STRING:
      let pointer = node.u.string.map { UnsafePointer($0) }
      guard let text = MpvText.string(pointer) else { return nil }
      payload += text.utf8.count
      return payload <= Self.maxPayloadBytes ? text : nil
    case MPV_FORMAT_FLAG: return node.u.flag != 0
    case MPV_FORMAT_INT64: return node.u.int64
    case MPV_FORMAT_DOUBLE: return node.u.double_
    case MPV_FORMAT_BYTE_ARRAY:
      guard let bytes = node.u.ba?.pointee, let base = bytes.data else { return nil }
      let count = Int(bytes.size)
      payload += count
      guard payload <= Self.maxPayloadBytes else { return nil }
      return Data(bytes: base, count: count)
    case MPV_FORMAT_NODE_ARRAY:
      guard let list = node.u.list?.pointee else { return [Any]() }
      var out: [Any] = []
      let count = Int(list.num)
      out.reserveCapacity(min(count, 256))
      for index in 0..<count {
        guard let values = list.values else { break }
        guard let item = read(values[index], depth: depth + 1) else {
          if entries > Self.maxEntries || payload > Self.maxPayloadBytes { return nil }
          continue
        }
        out.append(item)
      }
      return out
    case MPV_FORMAT_NODE_MAP:
      guard let list = node.u.list?.pointee else { return [String: Any]() }
      var out: [String: Any] = [:]
      for index in 0..<Int(list.num) {
        guard let keys = list.keys, let values = list.values, let rawKey = keys[index],
          let key = MpvText.string(UnsafePointer(rawKey))
        else { continue }
        guard let item = read(values[index], depth: depth + 1) else {
          if entries > Self.maxEntries || payload > Self.maxPayloadBytes { return nil }
          continue
        }
        out[key] = item
      }
      if out["data"] is Data || out.values.contains(where: { $0 is Data }) {
        let width = (out["w"] as? Int64) ?? -1
        let height = (out["h"] as? Int64) ?? -1
        if out["w"] != nil || out["h"] != nil {
          guard width > 0, height > 0, width <= Self.maxImageSide, height <= Self.maxImageSide,
            width * height <= Self.maxImagePixels
          else { return nil }
        }
      }
      return out
    default:
      return nil
    }
  }
}
