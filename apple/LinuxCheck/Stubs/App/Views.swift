// The views the tests or the extracted members name. `scripts/check-swift-linux.sh`
// adds the app's own members to the empty ones.

enum CashFlowSankeyCard {}
enum ChangeKindMenu {}
enum KindMoveToast {}
enum LoanInspector {}
enum RecurringTab {}
enum StatementDrop {}
enum SummaryPanel {}
enum SyncPill {}
enum TopBar {}
enum WealthTab {}

struct OnboardingSheet {
    let isFirstRun: Bool
    let takenNames: [String]
    let create: (String, String, Int64) -> Void
}

struct RenameSheet {
    let title: String
    let name: String
    let takenNames: [String]
    let save: (String) -> Void
}
