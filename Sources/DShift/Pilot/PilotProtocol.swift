import Foundation

enum PilotProtocol {
    static func request(
        model: PilotModel, instructions: String, tools: [JSON], input: [JSON], previousResponseID: String? = nil
    ) -> JSON {
        var body: JSON = [
            "model": model.model,
            "instructions": instructions,
            "tools": tools,
            "input": input,
            "store": false,
            "parallel_tool_calls": false,
        ]
        if let tier = model.serviceTier { body["service_tier"] = tier }
        if let effort = model.effort { body["reasoning"] = ["effort": effort] }
        if let previousResponseID { body["previous_response_id"] = previousResponseID }
        return body
    }

    static func steer(_ text: String, responseID: String) -> JSON {
        ["type": "response.steer", "previous_response_id": responseID, "input": text]
    }

    static func items(for input: PilotInput) -> [JSON] {
        switch input {
        case .user(let text, let jpeg):
            [["type": "message", "role": "user", "content": content(text: text, jpeg: jpeg)]]
        case .toolResults(let results, let userText):
            items(results: results, userText: userText)
        }
    }

    static func items(results: [PilotToolResult], userText: String?) -> [JSON] {
        var items: [JSON] = results.map {
            [
                "type": "function_call_output", "call_id": $0.callID,
                "output": content(text: $0.text, jpeg: $0.jpeg),
            ]
        }
        if let userText, !userText.isEmpty { items += Self.items(for: .user(text: userText, jpeg: nil)) }
        return items
    }

    static func encode(_ body: JSON) throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
    }

    static func decode(_ data: Data) throws -> JSON {
        guard let event = (try? JSONSerialization.jsonObject(with: data)) as? JSON else {
            throw PilotError.transport("The model server sent a message that is not valid JSON.")
        }
        return event
    }

    static func decode(line: String) throws -> JSON? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return payload.isEmpty || payload == "[DONE]" ? nil : try decode(Data(payload.utf8))
    }

    static func events(from event: JSON, calls: inout [String: String]) throws -> [PilotStreamEvent] {
        let response = event["response"] as? JSON
        let item = event["item"] as? JSON
        let isCall = item?["type"] as? String == "function_call"

        switch event["type"] as? String {
        case "response.created":
            calls.removeAll()
            return [.responseStarted(id: response?["id"] as? String ?? "")]
        case "response.output_text.delta":
            return (event["delta"] as? String).map { [.text($0)] } ?? []
        case "response.output_item.added":
            guard isCall, let callID = item?["call_id"] as? String else { return [] }
            if let itemID = item?["id"] as? String { calls[itemID] = callID }
            return [.callStarted(callID: callID, name: item?["name"] as? String ?? "")]
        case "response.function_call_arguments.delta":
            guard let itemID = event["item_id"] as? String, let callID = calls[itemID],
                let delta = event["delta"] as? String
            else { return [] }
            return [.callArguments(callID: callID, delta: delta)]
        case "response.output_item.done":
            guard isCall, let callID = item?["call_id"] as? String else { return [] }
            return [.callFinished(callID: callID, arguments: item?["arguments"] as? String ?? "")]
        case "response.completed":
            return [finished(response, steered: false)]
        case "response.incomplete":
            let reason = (response?["incomplete_details"] as? JSON)?["reason"] as? String
            guard reason == "steered" else {
                throw PilotError.transport("The model stopped early: \(reason ?? "unknown reason").")
            }
            return [finished(response, steered: true)]
        case "response.steer.failed":
            return [.steerFailed(errorMessage(event) ?? "The model could not take the new instruction.")]
        case "response.failed", "error":
            let message = errorMessage(event) ?? "The model server reported an error."
            throw isModelUnavailable(event) ? PilotError.modelUnavailable(message) : PilotError.transport(message)
        case let type? where type.hasPrefix("response.reasoning") || type == "response.in_progress":
            return [.activity]
        default:
            return []
        }
    }

    private static func nestedError(_ event: JSON) -> JSON? {
        event["error"] as? JSON ?? (event["response"] as? JSON)?["error"] as? JSON
    }

    private static func isModelUnavailable(_ event: JSON) -> Bool {
        let error = nestedError(event) ?? event
        return error["code"] as? String == "model_not_found"
            || ["model", "service_tier"].contains(error["param"] as? String)
    }

    static func errorMessage(_ event: JSON) -> String? {
        let nested = nestedError(event)
        return [nested?["message"], event["message"], nested?["code"], event["code"], event["error"]]
            .lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    static func historyItem(from event: JSON) -> JSON? {
        guard event["type"] as? String == "response.output_item.done", let item = event["item"] as? JSON else {
            return nil
        }
        switch item["type"] as? String {
        case "function_call":
            return item.filter { ["type", "call_id", "name", "arguments"].contains($0.key) }
        case "message":
            let parts = (item["content"] as? [JSON] ?? []).compactMap { $0["text"] as? String }
            guard !parts.isEmpty else { return nil }
            return [
                "type": "message", "role": "assistant",
                "content": parts.map { ["type": "output_text", "text": $0] },
            ]
        default:
            return nil
        }
    }

    static func keepingNewestImages(_ limit: Int, in history: [JSON]) -> [JSON] {
        var remaining = limit
        var trimmed = history
        for index in trimmed.indices.reversed() {
            for key in ["content", "output"] {
                guard var parts = trimmed[index][key] as? [JSON] else { continue }
                for part in parts.indices.reversed() where parts[part]["type"] as? String == "input_image" {
                    if remaining > 0 {
                        remaining -= 1
                    } else {
                        parts[part] = ["type": "input_text", "text": "[older screenshot removed]"]
                    }
                }
                trimmed[index][key] = parts
            }
        }
        return trimmed
    }

    private static func content(text: String, jpeg: Data?) -> [JSON] {
        var content: [JSON] = [["type": "input_text", "text": text]]
        if let jpeg {
            content.append([
                "type": "input_image", "image_url": "data:image/jpeg;base64,\(jpeg.base64EncodedString())",
                "detail": "original",
            ])
        }
        return content
    }

    private static func finished(_ response: JSON?, steered: Bool) -> PilotStreamEvent {
        let usage = response?["usage"] as? JSON
        let details = usage?["input_tokens_details"] as? JSON
        return .responseFinished(
            id: response?["id"] as? String ?? "", steered: steered,
            inputTokens: usage?["input_tokens"] as? Int ?? 0,
            cachedTokens: details?["cached_tokens"] as? Int ?? 0,
            outputTokens: usage?["output_tokens"] as? Int ?? 0)
    }
}
