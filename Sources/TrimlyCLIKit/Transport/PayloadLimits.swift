//
//  PayloadLimits.swift
//  TrimlyCLIKit
//
//  What a received payload must pass before any decoder sees it. Its length
//  is already bounded by the framing; this bounds how deep it nests.
//

import Foundation

enum PayloadLimits {
    static func accepts(_ payload: Data) -> Bool {
        isUTF8JSON(payload) && nestingDepth(of: payload) <= Limits.maximumDepth
    }

    /// `JSONDecoder` also reads UTF-16 and UTF-32, where the byte scan below can be
    /// led astray. Their JSON always holds a zero byte, and UTF-8 JSON never does.
    static func isUTF8JSON(_ payload: Data) -> Bool {
        !payload.contains(0)
    }

    /// The deepest `[` / `{` nesting in `json`, ignoring brackets in strings.
    /// Malformed input is left to the decoder; this only bounds depth.
    static func nestingDepth(of json: Data) -> Int {
        var depth = 0
        var deepest = 0
        var inString = false
        var escaped = false
        for byte in json {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                depth += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
            default: break
            }
        }
        return deepest
    }
}
