import Foundation

struct PilotActionStream {
    private static let actionsKey = Array("actions".utf8)

    private var depth = 0
    private var isInString = false
    private var isEscaped = false
    private var token: [UInt8] = []
    private var isActionsKey = false
    private var isInActions = false
    private var isCapturing = false
    private var object: [UInt8] = []
    private var emitted = 0

    mutating func append(_ delta: String) -> [Result<PilotAction, PilotError>] {
        var results: [Result<PilotAction, PilotError>] = []
        for byte in delta.utf8 {
            if isCapturing { object.append(byte) }
            if isInString {
                scanString(byte)
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                isInString = true
                if depth == 1 { token.removeAll(keepingCapacity: true) }
            case UInt8(ascii: ":") where depth == 1:
                isActionsKey = token == Self.actionsKey
            case UInt8(ascii: ",") where depth == 1:
                isActionsKey = false
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                open(byte)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth = max(depth - 1, 0)
                if depth == 1 { isInActions = false }
                if depth == 2, isCapturing {
                    isCapturing = false
                    emitted += 1
                    results.append(Self.action(from: try? JSONSerialization.jsonObject(with: Data(object))))
                }
            default:
                break
            }
        }
        return results
    }

    mutating func finish(_ full: String) -> [Result<PilotAction, PilotError>] {
        guard let arguments = (try? JSONSerialization.jsonObject(with: Data(full.utf8))) as? JSON else {
            return [.failure(.invalidAction("the arguments are not a complete JSON object"))]
        }
        guard let values = arguments["actions"] as? [Any] else {
            return [.failure(.invalidAction("missing \"actions\""))]
        }
        let objects = values.compactMap { $0 as? JSON }
        var results = objects.dropFirst(emitted).map { Self.action(from: $0) }
        emitted = max(emitted, objects.count)
        if objects.count < values.count {
            results.append(.failure(.invalidAction("every action must be an object")))
        }
        return results
    }

    private mutating func scanString(_ byte: UInt8) {
        if isEscaped {
            isEscaped = false
        } else if byte == UInt8(ascii: "\\") {
            isEscaped = true
        } else if byte == UInt8(ascii: "\"") {
            isInString = false
            return
        }
        if depth == 1 { token.append(byte) }
    }

    private mutating func open(_ byte: UInt8) {
        if depth == 1 {
            isInActions = isActionsKey && byte == UInt8(ascii: "[")
        } else if depth == 2, isInActions, byte == UInt8(ascii: "{") {
            isCapturing = true
            object.removeAll(keepingCapacity: true)
            object.append(byte)
        }
        depth += 1
    }

    private static func action(from value: Any?) -> Result<PilotAction, PilotError> {
        guard let json = value as? JSON else { return .failure(.invalidAction("the action is not valid JSON")) }
        do {
            return .success(try PilotAction(json: json))
        } catch {
            return .failure(error as? PilotError ?? .invalidAction(error.localizedDescription))
        }
    }
}
