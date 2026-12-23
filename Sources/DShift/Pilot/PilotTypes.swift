import AppKit

enum PilotError: LocalizedError, Equatable {
    case invalidAction(String)
    case blocked(String)
    case declined(String)
    case elementNotFound(Int)
    case transport(String)
    case modelUnavailable(String)
    case missingPermission(String)

    var kind: String {
        switch self {
        case .invalidAction: "invalid action"
        case .blocked: "blocked"
        case .declined: "declined"
        case .elementNotFound: "element not found"
        case .transport: "transport"
        case .modelUnavailable: "model unavailable"
        case .missingPermission: "missing permission"
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidAction(let reason): "Invalid action: \(reason)"
        case .blocked(let reason): "Blocked: \(reason)"
        case .declined(let reason): "The user declined: \(reason)"
        case .elementNotFound(let id): "Element \(id) is no longer on screen. Use the newest observation."
        case .transport(let reason), .modelUnavailable(let reason): reason
        case .missingPermission(let name): "\(name) permission is not granted."
        }
    }
}

struct PilotAnnotation: Equatable {
    enum Shape: String { case circle, box, arrow, text }
    let shape: Shape
    let frame: CGRect
    let text: String
}

enum PilotAction: Equatable {
    case press(element: Int)
    case setValue(element: Int, text: String)
    case click(CGPoint, count: Int, rightButton: Bool)
    case drag(from: CGPoint, to: CGPoint)
    case scroll(at: CGPoint?, dx: Int, dy: Int)
    case type(String)
    case key(String)
    case openApp(String)
    case openURL(URL)
    case wait(milliseconds: Int)
    case look
    case annotate(PilotAnnotation)
    case clearAnnotations

    init(json: JSON) throws {
        func text(_ key: String) throws -> String {
            guard let value = json[key] as? String, !value.isEmpty else {
                throw PilotError.invalidAction("missing \"\(key)\"")
            }
            return value
        }
        func integer(_ key: String) -> Int? { (json[key] as? NSNumber)?.intValue }
        func number(_ key: String) throws -> CGFloat {
            guard let value = json[key] as? NSNumber else { throw PilotError.invalidAction("missing \"\(key)\"") }
            return CGFloat(truncating: value)
        }
        func element() throws -> Int {
            guard let id = integer("element") else { throw PilotError.invalidAction("missing \"element\"") }
            return id
        }

        switch try text("do") {
        case "press": self = .press(element: try element())
        case "set_value": self = .setValue(element: try element(), text: json["text"] as? String ?? "")
        case "click":
            self = .click(
                CGPoint(x: try number("x"), y: try number("y")),
                count: min(max(integer("count") ?? 1, 1), 3),
                rightButton: json["button"] as? String == "right")
        case "drag":
            self = .drag(
                from: CGPoint(x: try number("x"), y: try number("y")),
                to: CGPoint(x: try number("to_x"), y: try number("to_y")))
        case "scroll":
            let point = json["x"] == nil ? nil : CGPoint(x: try number("x"), y: try number("y"))
            self = .scroll(at: point, dx: integer("dx") ?? 0, dy: integer("dy") ?? 0)
        case "type": self = .type(try text("text"))
        case "key": self = .key(try text("keys"))
        case "open_app": self = .openApp(try text("app"))
        case "open_url":
            guard let url = URL(string: try text("url")), ["http", "https"].contains(url.scheme?.lowercased()) else {
                throw PilotError.invalidAction("open_url needs an http or https URL")
            }
            self = .openURL(url)
        case "wait": self = .wait(milliseconds: min(max(integer("ms") ?? 200, 0), 3000))
        case "look": self = .look
        case "annotate":
            guard let shape = PilotAnnotation.Shape(rawValue: json["shape"] as? String ?? "") else {
                throw PilotError.invalidAction("unknown annotation shape")
            }
            let frame = CGRect(
                x: try number("x"), y: try number("y"),
                width: CGFloat(integer("w") ?? 120), height: CGFloat(integer("h") ?? 40))
            self = .annotate(PilotAnnotation(shape: shape, frame: frame, text: json["text"] as? String ?? ""))
        case "clear_annotations": self = .clearAnnotations
        case let other: throw PilotError.invalidAction("unknown action \"\(other)\"")
        }
    }
}

struct PilotElement: Equatable {
    let id: Int
    let role: String
    let label: String
    let frame: CGRect
    var isSecure = false
    var isEditable = false
}

struct PilotSpace: Equatable {
    var origin: CGPoint = .zero
    var scale: CGFloat = 1

    func toScreen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + point.x / scale, y: origin.y + point.y / scale)
    }

    func toModel(_ frame: CGRect) -> CGRect {
        CGRect(
            x: (frame.minX - origin.x) * scale, y: (frame.minY - origin.y) * scale,
            width: frame.width * scale, height: frame.height * scale)
    }
}

struct PilotObservation {
    var appName: String
    var bundleID: String
    var windowTitle: String
    var tree: String
    var elements: [Int: PilotElement]
    var focusedElement: PilotElement?
    var space = PilotSpace()
    var jpeg: Data?
}

@MainActor
protocol PilotEnvironment: AnyObject {
    func observe(includeImage: Bool) async throws -> PilotObservation
    func inspect(for action: PilotAction) async -> PilotObservation
    func perform(_ action: PilotAction) async throws
    func settle() async
}

enum PilotStreamEvent: Equatable {
    case activity
    case responseStarted(id: String)
    case text(String)
    case callStarted(callID: String, name: String)
    case callArguments(callID: String, delta: String)
    case callFinished(callID: String, arguments: String)
    case responseFinished(id: String, steered: Bool, inputTokens: Int, cachedTokens: Int, outputTokens: Int)
    case steerFailed(String)
}

struct PilotToolResult {
    let callID: String
    let text: String
    var jpeg: Data?
}

enum PilotInput {
    case user(text: String, jpeg: Data?)
    case toolResults([PilotToolResult], userText: String?)
}

@MainActor
protocol PilotTransport: AnyObject {
    var events: AsyncThrowingStream<PilotStreamEvent, Error> { get }
    var supportsSteering: Bool { get }
    func connect() async throws
    func send(_ input: PilotInput) async throws
    func steer(_ text: String) async throws
    func close()
}

struct PilotModel: Equatable {
    let id: String
    let title: String
    let model: String
    let serviceTier: String?
    let effort: String?
    let inputPrice: Double
    let cachedPrice: Double
    let outputPrice: Double
}

enum PilotVerdict: Equatable {
    case allow
    case confirm(String)
    case block(String)
}

enum PilotPhase: Equatable {
    case idle
    case listening
    case working(String)
    case confirming(String)
    case paused
    case finished(String)
    case failed(String)
}
