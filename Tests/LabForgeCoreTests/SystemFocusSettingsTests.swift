import Foundation
import Testing
@testable import LabForgeCore

@Suite struct SystemFocusSettingsTests {
    @Test func defaults() {
        let s = LabSettings()
        #expect(!s.autoSystemFocusEnabled)
        #expect(s.focusOnShortcutName == "LabForge 开启勿扰")
        #expect(s.focusOffShortcutName == "LabForge 关闭勿扰")
        #expect(LabSettings.defaultFocusOnShortcutName != LabSettings.defaultFocusOffShortcutName)
    }

    @Test func trimmingAndBlankFallback() {
        var s = LabSettings(autoSystemFocusEnabled: true, focusOnShortcutName: "  工作模式开 \n", focusOffShortcutName: "   ")
        #expect(s.autoSystemFocusEnabled)
        #expect(s.focusOnShortcutName == "工作模式开")
        #expect(s.focusOffShortcutName == LabSettings.defaultFocusOffShortcutName)

        s.focusOnShortcutName = ""
        #expect(s.focusOnShortcutName == LabSettings.defaultFocusOnShortcutName)
        s.focusOffShortcutName = "\t科研 关 "
        #expect(s.focusOffShortcutName == "科研 关")
    }

    @Test func codableRoundTrip() throws {
        let s = LabSettings(autoSystemFocusEnabled: true, focusOnShortcutName: "科研 开", focusOffShortcutName: "科研 关")
        let data = try LabPersistenceStore.makeEncoder().encode(s)
        let back = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: data)
        #expect(back == s)
        #expect(back.autoSystemFocusEnabled && back.focusOnShortcutName == "科研 开" && back.focusOffShortcutName == "科研 关")
    }

    @Test func legacyJSONDecodesWithDefaults() throws {
        let legacy = Data(#"{"appearanceMode":"dark","dailyTargetHours":5}"#.utf8)
        let s = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: legacy)
        #expect(s.appearanceMode == .dark && s.dailyTargetHours == 5)
        #expect(!s.autoSystemFocusEnabled)
        #expect(s.focusOnShortcutName == LabSettings.defaultFocusOnShortcutName)
        #expect(s.focusOffShortcutName == LabSettings.defaultFocusOffShortcutName)
    }

    @Test func messyJSONFallsBackPerKey() throws {
        let messy = Data(#"{"autoSystemFocusEnabled":"yes","focusOnShortcutName":"   ","focusOffShortcutName":42}"#.utf8)
        let s = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: messy)
        #expect(!s.autoSystemFocusEnabled)
        #expect(s.focusOnShortcutName == LabSettings.defaultFocusOnShortcutName)
        #expect(s.focusOffShortcutName == LabSettings.defaultFocusOffShortcutName)

        let padded = Data(#"{"autoSystemFocusEnabled":true,"focusOnShortcutName":"  专注 开 "}"#.utf8)
        let p = try LabPersistenceStore.makeDecoder().decode(LabSettings.self, from: padded)
        #expect(p.autoSystemFocusEnabled && p.focusOnShortcutName == "专注 开")
        #expect(p.focusOffShortcutName == LabSettings.defaultFocusOffShortcutName)
    }
}
