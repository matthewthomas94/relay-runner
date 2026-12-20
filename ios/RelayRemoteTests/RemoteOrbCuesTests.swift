import RelayAgentOrb
import RelayRemoteProtocol
import XCTest
@testable import RelayRemote

/// RR-649: the phone's orbs play the cue the Mac's chat maps for each agent.
final class RemoteOrbCuesTests: XCTestCase {
    func testTheMacsStateAndHeldMomentAreShownAsSent() {
        var cues = RemoteOrbCues()
        cues.update("george", orb: AgentOrbStatus(state: "working", hold: "command"), activity: .working)
        XCTAssertEqual(cues.cue("george").state, .working)
        XCTAssertEqual(cues.cue("george").hold, .command)
        cues.update("george", orb: AgentOrbStatus(state: "idle", hold: "permission"), activity: .ready)
        XCTAssertEqual(cues.cue("george"), AgentOrbCue(state: .idle, hold: .permission))
        cues.update("george", orb: AgentOrbStatus(state: "idle"), activity: .ready)
        XCTAssertNil(cues.cue("george").hold, "the card was answered")
        XCTAssertEqual(cues.cue("puck").state, .idle, "nothing reported yet")
    }

    func testEachNewPulsePlaysOnceAndTheFirstSeenNever() {
        var cues = RemoteOrbCues()
        cues.update("sky", orb: AgentOrbStatus(state: "idle", moment: "done", pulse: 41), activity: .ready)
        XCTAssertTrue(cues.cue("sky").pulses.isEmpty, "a moment from before the phone looked does not play")
        cues.update("sky", orb: AgentOrbStatus(state: "idle", moment: "done", pulse: 41), activity: .ready)
        XCTAssertTrue(cues.cue("sky").pulses.isEmpty)
        cues.update("sky", orb: AgentOrbStatus(state: "working", moment: "ticket", pulse: 42), activity: .working)
        XCTAssertEqual(cues.cue("sky").pulses.map(\.moment), [.ticket])
        cues.update("sky", orb: AgentOrbStatus(state: "working", moment: "heard", pulse: 1), activity: .working)
        XCTAssertEqual(cues.cue("sky").pulses.map(\.moment), [.ticket, .heard], "the Mac restarted its serials")
        cues.update("sky", orb: AgentOrbStatus(state: "working", moment: "wink", pulse: 2), activity: .working)
        XCTAssertEqual(cues.cue("sky").pulses.count, 2, "a moment this phone does not know is skipped")
    }

    func testAnOlderMacGivesTheStateItsActivityImplies() {
        var cues = RemoteOrbCues()
        let table: [(AgentActivity, AgentOrbState)] = [
            (.off, .stopped), (.starting, .idle), (.ready, .idle), (.working, .thinking),
            (.listening, .listening), (.playing, .responding),
        ]
        for (activity, state) in table {
            cues.update("puck", orb: nil, activity: activity)
            XCTAssertEqual(cues.cue("puck").state, state, activity.rawValue)
        }
        cues.update("puck", orb: AgentOrbStatus(state: "dancing"), activity: .working)
        XCTAssertEqual(cues.cue("puck").state, .thinking, "an unknown state falls back to the activity")
    }

    func testThePhonesOwnVoiceComesFirst() {
        let cue = AgentOrbCue(state: .working, hold: .read)
        XCTAssertEqual(RemoteOrbCues.shown(cue, talking: true, playing: true).state, .listening)
        XCTAssertEqual(RemoteOrbCues.shown(cue, talking: false, playing: true).state, .responding)
        XCTAssertEqual(RemoteOrbCues.shown(cue, talking: false, playing: false), cue)
        XCTAssertEqual(RemoteOrbCues.shown(cue, talking: true, playing: false).hold, .read, "a running tool still holds")
    }

    @MainActor
    func testEachAgentsOrbStartsWhereItsMacCardsDoes() {
        XCTAssertEqual(AgentsModel.orbPhase("puck"), 2.3, accuracy: 1e-9)
        XCTAssertEqual(AgentsModel.orbPhase("sky"), 9.2, accuracy: 1e-9)
    }
}
