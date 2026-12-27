import SwiftUI

/// The note after a restored row a loan had counted as an installment: it
/// asks for nothing and goes by itself, or with its button.
struct RestoredInstallmentToast: View {
    let notice: RestoredInstallment
    let store: AppStore

    var body: some View {
        CountdownToast(
            text: notice.text,
            undoTitle: String(localized: "Close"),
            help: String(localized: "Closes this note"),
            progress: notice.progress(at:)
        ) {
            store.dismissRestoredInstallment(notice.id)
        }
        // A sentence, not a word or two: on as many lines as it takes.
        .frame(maxWidth: Metrics.scaled(460))
        .fixedSize(horizontal: false, vertical: true)
        .task(id: notice.id) {
            // What is left of the window, as `KindMoveToast` counts it.
            let left = max(notice.deadline.timeIntervalSinceNow, 0)
            guard (try? await Task.sleep(for: .seconds(left))) != nil else { return }
            store.dismissRestoredInstallment(notice.id)
        }
    }
}
