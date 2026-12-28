import Foundation
import Testing
@testable import MouseLineCore

struct URLCommandTests {
    func command(_ string: String) -> URLCommand? {
        URL(string: string).flatMap(URLCommand.init(url:))
    }

    @Test func parsesEveryCommand() {
        #expect(command("mouseline://enable") == .setEnabled(true))
        #expect(command("mouseline://off") == .setEnabled(false))
        #expect(command("mouseline://toggle") == .setEnabled(nil))
        #expect(command("MouseLine://Toggle") == .setEnabled(nil))
        #expect(command("mouseline:toggle") == .setEnabled(nil))
        #expect(command("mouseline://toggle-app") == .toggleFrontmostApp)
        #expect(command("mouseline://settings") == .openSettings(pane: nil))
        #expect(command("mouseline://settings/calibration") == .openSettings(pane: "calibration"))
        #expect(command("mouseline://welcome") == .openWelcome)
    }

    @Test func shortFormMatchesStandardCommands() {
        for route in ["toggle", "enable", "disable", "toggle-app", "settings/calibration", "welcome"] {
            let standard = command("mouseline://" + route)
            #expect(standard != nil)
            #expect(command("mouseline:" + route) == standard)
        }
        #expect(command("MouseLine:Toggle?source=test#example") == .setEnabled(nil))
        #expect(command("mouseline:settings/gestures?pane=general") == .openSettings(pane: "gestures"))
    }

    @Test func missingOrInvalidCommandsStayInactive() {
        #expect(command("mouseline:") == nil)
        #expect(command("mouseline:?toggle") == nil)
        #expect(command("mouseline:#toggle") == nil)
        #expect(command("mouseline:run-script") == nil)
        #expect(command("other:toggle") == nil)
        #expect(command("mouseline://unknown/toggle") == nil)
    }

    @Test func rejectsUnknownInput() {
        #expect(command("mouseline://run-script") == nil)
        #expect(command("mouseline://") == nil)
        #expect(command("https://toggle") == nil)
        // An unknown pane still opens Settings, on the default pane.
        #expect(command("mouseline://settings/../../etc") == .openSettings(pane: nil))
    }
}
