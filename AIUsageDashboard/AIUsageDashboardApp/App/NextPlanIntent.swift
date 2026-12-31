import AppIntents
import Foundation

struct NextPlanIntent: AppIntent {
    static var title: LocalizedStringResource = "Which plan should I use next?"
    static var description = IntentDescription(
        "Read Tokei's saved plan recommendation without starting an agent or refreshing usage."
    )
    static var openAppWhenRun: Bool = false

    static var parameterSummary: some ParameterSummary {
        Summary("Which plan should I use next?")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let reader: SnapshotReader
        #if DEBUG
        if DemoFixture.isActive {
            // Never fall back to a real account snapshot in a demo session, even
            // before the demo's first refresh has written its fictional reading.
            guard let file = DemoFixture.launchSnapshotURL else {
                let text = "No usage snapshot is available. Launch Tokei and retry."
                return .result(value: text, dialog: IntentDialog(stringLiteral: text))
            }
            reader = SnapshotReader(fileURL: file, appIsRunning: { nil })
        } else {
            reader = SnapshotReader()
        }
        #else
        reader = SnapshotReader()
        #endif
        let text = RouteFormatting.answer(reader: reader)
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }
}

struct TokeiAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextPlanIntent(),
                    phrases: ["Which plan should I use next in \(.applicationName)?"],
                    shortTitle: "Which plan next?", systemImageName: "arrow.triangle.branch")
    }
}
