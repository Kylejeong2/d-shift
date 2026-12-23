import Foundation

enum PilotModels {
    static let selectionKey = "pilotModel"

    private static let deepSeekBase = URL(string: "https://api.deepseek.com")!

    private static let builtIn = [
        PilotModel(
            id: "fastest", title: "GPT-6.2 Sol Ultrafast", model: "gpt-6.2-sol", serviceTier: "ultrafast",
            effort: "low", inputPrice: 6, cachedPrice: 0.30, outputPrice: 30),
        PilotModel(
            id: "sol61", title: "GPT-6.1 Sol Ultrafast", model: "gpt-6.1-sol", serviceTier: "ultrafast",
            effort: "low", inputPrice: 12, cachedPrice: 0.60, outputPrice: 60),
        PilotModel(
            id: "terra", title: "GPT-6.1 Terra Fast", model: "gpt-6.1-terra", serviceTier: "fast",
            effort: "none", inputPrice: 2, cachedPrice: 0.10, outputPrice: 10),
        PilotModel(
            id: "deepseek", title: "DeepSeek Flash", model: "deepseek-flash", serviceTier: nil,
            effort: nil, inputPrice: 0, cachedPrice: 0, outputPrice: 0),
    ]

    static var all: [PilotModel] {
        guard Config.value("DSHIFT_PILOT_BASE_URL") != nil, let name = Config.value("DSHIFT_PILOT_MODEL") else {
            return builtIn
        }
        let custom = PilotModel(
            id: "custom", title: name, model: name, serviceTier: nil, effort: nil,
            inputPrice: 0, cachedPrice: 0, outputPrice: 0)
        return builtIn + [custom]
    }

    static var selected: PilotModel {
        let models = all
        func model(_ id: String?) -> PilotModel? { models.first { $0.id == id } }
        return model(UserDefaults.standard.string(forKey: selectionKey))
            ?? model(Config.value("DSHIFT_PILOT_MODEL_ID"))
            ?? builtIn[0]
    }

    static func select(_ model: PilotModel) {
        UserDefaults.standard.set(model.id, forKey: selectionKey)
    }

    static func fallback(for model: PilotModel) -> PilotModel? {
        switch model.id {
        case "fastest": builtIn.first { $0.id == "sol61" }
        case "sol61": builtIn.first { $0.id == "terra" }
        default: nil
        }
    }

    static func apiKey(for model: PilotModel) throws -> String {
        switch model.id {
        case "deepseek":
            return try key("DEEPSEEK_API_KEY", help: "No DeepSeek API key. Set DEEPSEEK_API_KEY in .env.")
        case "custom":
            return try key(
                "DSHIFT_PILOT_API_KEY",
                help: "No API key for the custom Pilot model. Set DSHIFT_PILOT_API_KEY in .env.")
        default:
            return try key(
                "OPENAI_API_KEY",
                help: "No OpenAI API key. Set one from the menu bar icon > Set OpenAI API Key, "
                    + "or OPENAI_API_KEY in .env.")
        }
    }

    @MainActor
    static func makeTransport(for model: PilotModel, instructions: String, tools: [JSON]) throws -> PilotTransport {
        let apiKey = try Self.apiKey(for: model)
        switch model.id {
        case "deepseek":
            return PilotHTTPTransport(
                model: model, instructions: instructions, tools: tools, apiKey: apiKey, baseURL: deepSeekBase)
        case "custom":
            return PilotHTTPTransport(
                model: model, instructions: instructions, tools: tools, apiKey: apiKey,
                baseURL: try validatedBase(Config.value("DSHIFT_PILOT_BASE_URL") ?? ""))
        default:
            return PilotSocketTransport(model: model, instructions: instructions, tools: tools, apiKey: apiKey)
        }
    }

    static func validatedBase(_ text: String) throws -> URL {
        guard let url = URL(string: text), let host = url.host()?.lowercased(),
            url.scheme?.lowercased() == "https"
                || (url.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
        else {
            throw PilotError.transport("DSHIFT_PILOT_BASE_URL must use https, or http on localhost.")
        }
        return url
    }

    private static func key(_ name: String, help: String) throws -> String {
        guard let value = Config.value(name) else { throw PilotError.transport(help) }
        return value
    }
}
