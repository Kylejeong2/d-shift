import Testing

@testable import DShift

struct PilotVoiceCommandTests {
    @Test(arguments: ["Stop.", "stop it", "Stop, stop!", "please stop now", "Cancel that", "no, stop"])
    func stops(text: String) { #expect(PilotVoiceCommand.parse(text) == .stop) }

    @Test(arguments: ["Hang on", "wait", "okay, hold on please"])
    func pauses(text: String) { #expect(PilotVoiceCommand.parse(text) == .pause) }

    @Test(arguments: ["Continue.", "resume", "okay keep going"])
    func resumes(text: String) { #expect(PilotVoiceCommand.parse(text) == .resume) }

    @Test(arguments: ["stop the music", "cancel my 3 pm meeting", "no", "wait for the download, then open it", ""])
    func treatsTheRestAsInstructions(text: String) { #expect(PilotVoiceCommand.parse(text) == .instruction) }

    @Test func leansTowardStoppingDuringARun() {
        #expect(PilotVoiceCommand.parse("Stop doing that", isRunning: true) == .stop)
        #expect(PilotVoiceCommand.parse("okay stop the music", isRunning: true) == .stop)
        #expect(PilotVoiceCommand.parse("Hang on a second", isRunning: true) == .pause)
        #expect(PilotVoiceCommand.parse("wait for the page to load", isRunning: true) == .instruction)
    }

    @Test func answersOnlyWhileConfirming() {
        #expect(PilotVoiceCommand.parse("Don\u{2019}t", isConfirming: true) == .no)
        #expect(PilotVoiceCommand.parse("Send it", isConfirming: true) == .yes)
        #expect(PilotVoiceCommand.parse("send it") == .instruction)
    }
}
