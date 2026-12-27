#!/usr/bin/env bash
#
# Compiles the app's non-UI Swift and runs its tests on Linux, without a Mac:
# the package in `apple/LinuxCheck`, over the app's own files.
#
#   scripts/check-swift-linux.sh                       everything
#   scripts/check-swift-linux.sh build                 only `swift build`
#   scripts/check-swift-linux.sh test --filter Loan    any `swift` arguments
#
# Swift is the one on PATH, else the Docker image of the release Xcode 27 has;
# `SWIFT_IMAGE` asks for an image by name. Needs cargo either way.

set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_dir="${root_dir}/apple/LinuxCheck"
app_dir="${root_dir}/apple/Sparagne/Sparagne"
bindings="${root_dir}/apple/SparagneCore/Sources/SparagneCore/SparagneCore.swift"
generated="${package_dir}/Generated"
image="${SWIFT_IMAGE:-swift:6.4-noble}"

cd "${root_dir}"
work_dir="$(mktemp -d)"
trap 'rm -rf "${work_dir}"' EXIT

# Only a file that changed is written, so an unchanged one costs no rebuild.
install_file() {
    mkdir -p "$(dirname "$2")"
    cmp -s "$1" "$2" || cp "$1" "$2"
}

echo "==> Building the Rust core"
cargo build --release --package sparagne_core
library="${CARGO_TARGET_DIR:-${root_dir}/target}/release/libsparagne_core.a"

echo "==> Generating the C header"
# As in `apple/build-core.sh`.
cargo run --quiet --package sparagne_core --features cli --bin uniffi-bindgen -- \
    generate --library "${library}" --language swift --out-dir "${work_dir}" --no-format
if ! cmp -s "${work_dir}/SparagneCore.swift" "${bindings}"; then
    echo "error: ${bindings#"${root_dir}"/} is not what the core generates now." >&2
    echo "       Run apple/build-core.sh on a Mac, or commit the generated file:" >&2
    diff "${bindings}" "${work_dir}/SparagneCore.swift" | head -20 >&2 || true
    exit 1
fi
install_file "${work_dir}/SparagneCoreFFI.h" "${generated}/SparagneCoreFFI.h"
install_file "${work_dir}/SparagneCoreFFI.modulemap" "${generated}/module.modulemap"
install_file "${library}" "${generated}/libsparagne_core.a"

# What needs no window but lives in a view's file: `extract FILE NAME...` takes
# out of it each top-level type or extension NAME, or only the member of
# `Type/member`, relying on the braces being indented as they are in this
# repository. The compiler still reports the app's own file and lines.
extract() {
    local file="$1" name out
    shift
    # Not the app's file name, which the compiler warns about seeing twice.
    out="${work_dir}/Extracted/$(basename "${file}" .swift)+Extracted.swift"
    # Imported for the views alone.
    grep '^import ' "${app_dir}/${file}" | grep -v UniformTypeIdentifiers > "${out}"
    for name in "$@"; do
        awk -v file="${app_dir}/${file}" -v type="${name%%/*}" -v member="${name#"${name%%/*}"}" '
            BEGIN {
                modifiers = "(@[A-Za-z]+ |[a-z]+ )*"
                if (member != "") {
                    sub("^/", "", member)
                    indent = "    "
                    start = "^" indent modifiers "(func|enum|struct|static let|static var) " member "[^A-Za-z0-9_]"
                } else {
                    start = "^" modifiers "(enum|struct|class|extension) " type "([^A-Za-z0-9_.]|$)"
                }
            }
            !inside && $0 ~ start {
                if (member != "") print "extension " type " {"
                # An attribute such as @Observable is on the line before.
                attribute = previous ~ ("^" indent "@[A-Za-z]+$") ? previous "\n" : ""
                printf "#sourceLocation(file: \"%s\", line: %d)\n%s", file, NR - (attribute != ""), attribute
                found = inside = NR
            }
            inside { print }
            # A member can be a line of its own.
            inside && ($0 == indent "}" || inside == NR && $0 !~ /[[({,]$/) {
                inside = 0
                print "#sourceLocation()"
                if (member != "") print "}"
            }
            { previous = $0 }
            END { exit !found || inside }
        ' "${app_dir}/${file}" >> "${out}" || {
            echo "error: no ${name} in ${file}: fix its line in ${BASH_SOURCE[0]}." >&2
            exit 1
        }
    done
    install_file "${out}" "${generated}/Extracted/$(basename "${out}")"
}

mkdir "${work_dir}/Extracted"

extract App/SparagneApp.swift Notification.Name
extract Support/AppShortcut.swift AppShortcut
extract Support/Palette.swift Ink Color Metrics
extract Support/VaultExporter.swift VaultExporter
extract Views/Chrome/FloatingList.swift FloatingListModel FloatingList
extract Views/Chrome/StatusLine.swift StatusItem
extract Views/Chrome/SyncPill.swift SyncPill/symbol
extract Views/Chrome/SidePanelLayout.swift WindowWidth
extract Views/Chrome/TopBar.swift TopBar/showsPeople
extract Views/HelpSheet.swift HelpKey
extract Views/Import/StatementDrop.swift StatementDrop/accepts
extract Views/Import/StatementWhy.swift StatementText
extract Views/KindMoveToast.swift KindMoveToast/text
extract Views/Ledger/CategoryCompletion.swift \
    CategoryCandidate CategoryCompletion CategoryCompletionModel FloatingList
extract Views/Ledger/CommandPalette.swift PaletteAction CommandPaletteModel
extract Views/Ledger/EnvelopeSelect.swift EnvelopeChoice EnvelopeChoiceModel
extract Views/Ledger/LedgerColumns.swift LedgerColumn LedgerColumnWidths
extract Views/Ledger/LedgerRow.swift GridColumn LedgerAccessibility
extract Views/Ledger/SelectionBar.swift ChangeKindMenu/change
extract Views/Ledger/SummaryPanel.swift SummaryPanel/width
extract Views/Ledger/TransferEndsPopover.swift TransferEnds
extract Views/QuickAdd/QuickAddPanel.swift QuickAddSave
extract Views/Recurring/RecurringControls.swift RecurringAmount
extract Views/Recurring/RecurringTab.swift RecurringTab/inspectorWidth
extract Views/Setup/CategoryTable.swift CategoryDraft
extract Views/Setup/EnvelopeTable.swift \
    EnvelopeField EnvelopeCapKind EnvelopeDraftError EnvelopePatch EnvelopeDraft
extract Views/Setup/WalletTable.swift WalletField WalletDraft
extract Views/Sheets.swift VaultNaming
extract Views/Summary/CashFlowSankeyCard.swift \
    CashFlowSankeyCard/Period CashFlowSankeyCard/periodTitle
extract Views/Wealth/LoanInspector.swift LoanInspector/unlinkMessage
extract Views/Wealth/WealthPieces.swift LoanSheetRequest
extract Views/Wealth/WealthTab.swift WealthTab/inspectorWidth

# What an earlier run took out and this one does not.
for file in "${generated}/Extracted/"*.swift; do
    [ -e "${work_dir}/Extracted/$(basename "${file}")" ] || rm "${file}"
done

if [ -z "${SWIFT_IMAGE:-}" ] && command -v swift >/dev/null; then
    run_swift() { (cd "${package_dir}" && swift "$@"); }
else
    run_swift() {
        # As the caller, so the build folder is theirs. The path is the same
        # inside, because the build and `#filePath` hold absolute ones.
        # With a passwd entry for that user: the image has none for a CI
        # runner's id, and `NSUserName()`, which signs the rows, would be
        # empty.
        printf 'root:x:0:0:root:/root:/bin/sh\n' > "${work_dir}/passwd"
        if [ "$(id -u)" -ne 0 ]; then
            printf 'runner:x:%s:%s:runner:/tmp:/bin/sh\n' "$(id -u)" "$(id -g)" >> "${work_dir}/passwd"
        fi
        docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp \
            --volume "${work_dir}/passwd:/etc/passwd:ro" \
            --volume "${root_dir}:${root_dir}" --workdir "${package_dir}" \
            "${image}" swift "$@"
    }
fi

if [ $# -gt 0 ]; then
    run_swift "$@"
else
    echo "==> swift build"
    run_swift build
    echo "==> swift test"
    run_swift test
fi
