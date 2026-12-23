import Foundation

/// What a chat reaches outside itself for. Tests swap these to script the model and stay off the user's real data.
@MainActor
struct ChatServices {
    var stream: (_ system: String, _ messages: [JSON], _ tools: [JSON]) -> AsyncThrowingStream<StreamEvent, Error>
    var tools: (AppTracker) -> [Tool]
    var memoryOverview: () -> String
    var isAutoModeOn: () -> Bool
    var recordHistory: (_ role: String, _ text: String, _ app: String?, _ chat: UUID) -> Void
    var archiveDir: URL

    static let live = ChatServices(
        stream: { ClaudeClient.stream(system: $0, messages: $1, tools: $2) },
        tools: liveTools,
        memoryOverview: { Memory.overview() },
        isAutoModeOn: { AutoMode.isOn },
        recordHistory: { ChatHistory.append(role: $0, text: $1, app: $2, chat: $3) },
        archiveDir: ChatArchive.dir
    )

    private static func liveTools(tracker: AppTracker) -> [Tool] {
        var available: [Tool] = [
            ReadScreenTool(tracker: tracker), ScreenshotTool(tracker: tracker), MemorySearchTool(), MemoryWriteTool(),
            DiagramTool(), ScratchpadTool(),
        ]
        if let codexPath = ComputerUseTool.locateCodex() {
            available.append(ComputerUseTool(codexPath: codexPath))
        }
        if OpenAIClient.hasKey {
            available.append(OverlayTool(tracker: tracker))
            available.append(ModelTool())
        }
        return available
    }
}
