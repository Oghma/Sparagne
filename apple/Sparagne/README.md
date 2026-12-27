# Sparagne (macOS app)

SwiftUI/macOS front end for Sparagne v2. It depends on the local `../SparagneCore` Swift package,
which wraps the Rust core over UniFFI; run `bash ../build-core.sh` once after
cloning to produce its XCFramework.

The app owns no domain state: every view is a query on the core and every
action is a command (`AppStore` is the only thing that talks to `CoreClient`,
which is the only thing that talks to `CoreHandle`).

## Layout

| Path | What |
|---|---|
| `Sparagne/Core/CoreClient.swift` | The `CoreHandle` wrapper, the database location and the `Date` ↔ RFC 3339 conversions |
| `Sparagne/Model/AppStore.swift` | `@Observable` store: vaults, snapshot, transactions, filters, deferred undo, errors |
| `Sparagne/Model/TransactionRow.swift` | Table row derived from a `TransactionView` plus the vault snapshot |
| `Sparagne/Model/LedgerModel.swift` | `MonthKey` and the calendar arithmetic behind it, `LedgerDirection`, `LedgerTab` and `LedgerSummary` |
| `Sparagne/App/` | The app entry (`SparagneApp`: menus and shortcuts), `ContentView`, `WindowChrome` (the traffic lights inside the top bar, a draggable bar) and `LaunchOptions` (`-SparagneDatabase`, `-SparagneTab`) |
| `Sparagne/Views/Chrome/` | The window's own chrome: the 44 pt `TopBar` (vault selector, month stepper, search, due pill, Add, `SyncPill`), the `SheetTabBar` along the bottom with each tab's `StatusLine` |
| `Sparagne/Views/Ledger/` | The Mastro tab: `LedgerWindow` (top bar, sheet, tab bar), `FilterBar`, the `LedgerGrid` ruled sheet, `SearchResultsView` (a search past the month), `LedgerRow` (with the pending recurring rows), `SelectionBar`, `SummaryPanel`, the command palette |
| `Sparagne/Views/QuickAdd/` | The ⌘K panel: the parsed line as chips, and the command palette after `>` |
| `Sparagne/Views/Summary/` | The Riepilogo tab: the to-do strip, KPI cards, cap bars, the month-by-month table, the people and envelopes cards, two charts, the `CashFlowSankeyCard`, the category list, the heaviest expenses and the months × categories grid |
| `Sparagne/Views/Recurring/` | The Ricorrenze tab: to confirm, next 30 days, templates table and inspector |
| `Sparagne/Views/Wealth/` | The Patrimonio tab (⌘5): `WealthTab` (the three cards, the table and the inspector), `HouseTable` (the Case card), `LoanTable`, `LoanInspector` with its `LoanChartView` and the Casa group, the `LoanSheet` (new and edit, with «Casa», «Intestato a» and the «Chi paga le rate» list `PayersField`), `AssetSheet` (a home) with `OwnersField`, `LoanEventSheet` and `LoanScheduleSheet`, `WealthShown` (the household's or one person's figures), `WealthPieces` |
| `Sparagne/Views/Setup/` | The Setup tab (⌘6, ⌘⇧C): vault card, wallets, envelopes and categories as editable tables, the merge sheet |
| `Sparagne/Model/YearModel.swift` | `YearSummary.build`, the arithmetic behind the Riepilogo; beside it in `Model/` `CashFlowSankey` and `SankeyLayout` (the cash-flow graph and its geometry), `SummaryCategories`, `CategoryHeat`, `EnvelopeYear`, `FixedCosts` and `SummaryTodo` |
| `Sparagne/Views/Chrome/PersonSegments.swift` | The person control, shared by the Mastro's filter bar and the Riepilogo's heading |
| `Sparagne/Model/AppStore+Loans.swift`, `LoanDraft.swift`, `PayersDraft.swift` | The loan commands (create with its payers' templates in one batch, events, payers, keeping every payer template at its part of the current installment) and the form as typed, turned into terms with the error of each field; `PayersDraft` checks the parts (shares add up, one rest, fixed above the installment) and previews each payer's part |
| `Sparagne/Model/AppStore+Assets.swift`, `AssetDraft.swift`, `OwnersDraft.swift` | The home commands (create, edit, archive, set a loan's home and owners) and the forms as typed |
| `Sparagne/Model/Wealth*.swift` | The Patrimonio's arithmetic and words, tested without a window: `WealthFigures` (liquidity, debt, net worth with the homes, as the core's `wealth_summary` gives them), `WealthLoans`, `WealthChart`, `WealthEventEffect`, `WealthText` |
| `Sparagne/Model/` (other) | Pure models, tested without a window: `LedgerLines` (due periods among the rows), `LedgerCursor` (where each key moves the grid's cursor), `LedgerEditor` (the cell being typed into, written when it is left), `RowDraft`, `SheetStats`, `QuickAddTokens`, `SyncPillState`, `RecurringAgenda` / `RecurringDraft` / `RecurringNext` / `RecurringMonthly` (refunds net, transfers nowhere) / `RecurringKindChange`, `ScheduleDraft` (the Quando that Ricorrenze and Riparto both edit) |
| `Sparagne/Views/ManagementSheet.swift` | Vault picker plus wallet and envelope balances and management (⌘⇧M); the window has no sidebar |
| `Sparagne/Views/Sheets.swift` | Onboarding, new wallet/envelope, rename and edit-envelope sheets |
| `Sparagne/Views/SyncViews.swift` | The rejected-changes and share sheets (the sync status is the top bar's `SyncPill`) |
| `Sparagne/Views/UndoToast.swift` | The undo bar after a void, and the countdown card the toasts of Distribuisci and of a move share |
| `Sparagne/Sync/` | Transport, typed HTTP API, account and token store, and the sync engine |
| `Sparagne/Support/` | Money and date formatting (`Formatters.swift`), the mockup's own money format (`LedgerFormat.swift`), the fixed dark palette, type scale and metrics (`Palette.swift`), the quick-add preview line (`QuickAddSummary.swift`), error headlines (`ErrorMessages.swift`) |

Sync is off until an account is set up in Settings: server address, then
Register or Log In. From then on the account's username signs every command,
the engine pushes and pulls each vault after every change and every 60 s, and
the owner of a vault can share it from the Vault menu.

The database lives at
`~/Library/Application Support/Sparagne/sparagne.sqlite`, which the sandbox
resolves inside the app container.

## Keyboard

The window has no toolbar: the top bar and the sheet tabs along the bottom
(Riepilogo · Mastro · Ricorrenze · Setup) are drawn by the app. The shortcuts
that reach across the whole window (`SparagneApp.swift`'s menu commands) are:

| Key | Action |
|---|---|
| `⌘1` … `⌘6` | the Riepilogo, Mastro, Ricorrenze, Riparto, Patrimonio and Setup tabs (View menu) |
| `⌘K` | quick-add panel over the sheet; a leading `>` turns it into the command palette |
| `⌘D` | duplicate the last row |
| `⌘F` | go to the Mastro and focus the search field in the top bar |
| `⌘E` | export the rows on screen as CSV, a wider search's results included |
| `⌘⇧M` | management sheet: vault, wallets, envelopes, recurring |
| `⌘⇧C` | the Setup tab: wallets, envelopes and categories |
| `⌘⇧V` / `⌘⇧T` | show voided rows / show transfers |
| `⌥←` / `⌥→` | previous / next month |

Month | Year | All beside the search field says how far it looks. Within the
month the grid narrows as you type; over the year or the whole vault the rows
found are listed under their months, newest first, in the grid's columns but
only to read, and under the same filters (direction, person, flow, chips). A
click on one opens its month with the row selected.

The Mastro's grid is edited a cell at a time, as a spreadsheet is
(`LedgerEditor`, `LedgerCursor`). A click selects a cell, a double click
types into it, and a cell is written the moment it is left, whichever way:
another cell, a click outside the grid, another tab, month or list, or
quitting. Only that cell's field goes out, and each one is its own Edit ▸
Undo step. The new line at the bottom is recorded when the cursor leaves it
with an amount in it.

| Key | On a selected cell | While typing into it |
|---|---|---|
| a character | replaces what the cell says | types |
| `↩` / `F2` | types into it, keeping what it says | writes it, the cell stays selected; on the new line, records it |
| `⇥` / `⇧⇥` | next / previous cell, onto the next row at the end of a line | writes it and moves on |
| `↑` `↓` | the cell above / below | writes it and moves on (in the CATEGORY and ENVELOPE lists, moves in the list) |
| `←` `→` | the cell to the left / right | moves the caret |
| `esc` | no cursor; on the new line, empties it | puts the cell back as it was |
| `⌫` | empties the cell and types into it | deletes a character |
| `⌘⌫` | deletes the row | |

With no cell selected, `⌫` deletes the rows picked with `⌘`-click and
`⇧`-click (`⌘A` picks them all), or the row under the pointer.

A delete shows a toast that takes it back for five seconds; after that `⌘Z`
still does, and so does Restore in the menu of a deleted row (View ▸ Show
Deleted). The very same row comes back, still tied to the recurring period, the
loan or the statement line that recorded it. It is refused, with the reason, when
its wallet or envelope was archived since, when it would break an envelope's cap
or take below zero one that may not go there, and for a transfer of a Riparto
period that was undone. Every Mac must run the new version first
(`docs/DEPLOY.md` §8.7).

### Changing an entry's kind

A sign in the IMPORTO cell names the kind, by ⌘K's grammar: `+` income, `-` or
`−` expense, `r` refund. On a stored row a sign naming another kind changes the
kind (and the amount, if the number changed too); the row's own sign, or none,
changes the amount alone. On the new line a sign wins over the list on screen.
The other ways in are the row's context menu (Change Kind), the selection's menu
and the selection bar (several rows at once), and ⌘K's Change to Income /
Expense / Refund. ⌘Z undoes the change. When rows move to the other list a toast
says so, and its Show button goes to them.

It is not offered for transfers, deleted rows, opening balances or a read-only
vault. The row is voided and recreated with the same fields in one local batch,
the void first, so the new row is checked against the final balance. The new row
has a new id, and "recorded by" becomes whoever made the change.

Known limits:

- Two devices changing the same row at the same time leave two rows.
- The new row carries the fields this device had: an edit to the same row made
  on another device and not pulled yet is overwritten, where a patch would have
  kept it.
- The batch is all-or-nothing only on this device: the server judges each command
  on its own. If the void is accepted and the new row refused (its wallet,
  envelope or category archived elsewhere meanwhile), the row disappears into the
  refused changes, as with a statement replacement.
- A recreated income counts toward the next allocation (Riparto).
- A re-import of the same statement does not bring the old row back, but the new
  row is no longer linked to the import.
- A recurring period stays recorded, and the new row is not linked to its template.
- Changing the same row's kind twice: ⌘Z only goes back one change.

### Transfers

A transfer's two ends are picked in a From / To popover, opened with `↩` or a
double click on its route cell (ENVELOPE for a transfer between envelopes, WALLET,
when that column is shown, for one between wallets) or from the row menu's Edit
From / To…. `⇄` or space swaps the two; both ends are always saved together. The
row menu's Duplicate copies a transfer dated today; `⌘D` still skips transfers. A
transfer's CATEGORY and PERSON cells cannot be typed into.

### Recurring templates

A template is an expense, an income, a refund or a transfer between two wallets
(From / To, no envelope, category or person). A refund shows with `+` in the
refund colour and lowers the monthly and agenda totals; a transfer shows as
"A → B" and counts nowhere. A template that pays a loan says "Paga una rata
di …" in the inspector, its amount is read-only ("segue il piano") and it
cannot change kind; each of a loan's payers records its own part. The arrow
beside a payer in the loan inspector («Apri ricorrenza») opens the Ricorrenze
tab on that template.

The inspector's "…" menu has Change to… with the other kinds (Expense, Income,
Refund, Transfer). A transfer takes the money from the template's own wallet
and asks for the destination in a popover; a template with no wallet cannot
become one. It asks for
confirmation: the template is archived, and a copy of the other
kind starts from the first period after the last one recorded or skipped. ⌘Z
archives the copy and restores the original, until a period of either is
recorded or skipped or one of the two is edited; then it changes nothing and
says so.
It is refused while periods are waiting, when the owner has left (not for a
transfer, which names no owner), with unsaved edits, for an archived template,
for one that pays a loan, in a read-only vault, and when no periods are
left. Restoring the archived original brings its missed periods back. As with
an entry, the server judges the archive and the copy on their own: if it takes
the archive and refuses the copy, the template is left archived with no copy, the
refusal is in the sync review, and Restore brings it back.

With two or more wallets "Any wallet" is no longer offered and a new template
takes the default wallet; an existing template without one shows a warning,
because the core cannot record it. A template with an envelope still cannot go
back to Unallocated.

## Commands

```sh
xcodegen generate
xcodebuild -project Sparagne.xcodeproj -scheme Sparagne -destination 'platform=macOS' build
xcodebuild -project Sparagne.xcodeproj -scheme Sparagne -destination 'platform=macOS' test
```

The generated `Sparagne.xcodeproj`, build products and `.build` directories
are git-ignored; regenerate the project with `xcodegen generate` any time
`project.yml` changes.

## Demo data

The core's fixture writes a year of a two-person household, up to today,
into a database of its own, with a home owned half each, its mortgage paid
by two templates, a refund and a transfer template and a car loan. The app opens it with `-SparagneDatabase
demo.sqlite` (the **Sparagne Demo** scheme passes it) and never syncs it; the
top bar shows a DEMO badge next to the vault and the sync pill says "Local
only". `-SparagneTab summary|ledger|recurring|setup` opens the window on one
tab:

```sh
# Run from Xcode, sandboxed:
cargo run -p sparagne_core --example seed -- \
  "$HOME/Library/Containers/it.oghma.sparagne/Data/Library/Application Support/Sparagne/demo.sqlite" --replace
# Built with CODE_SIGNING_ALLOWED=NO:
cargo run -p sparagne_core --example seed -- \
  "$HOME/Library/Application Support/Sparagne/demo.sqlite" --replace
open Sparagne.app --args -SparagneDatabase demo.sqlite -SparagneTab ledger
```
