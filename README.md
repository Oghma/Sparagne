# Sparagne

Sparagne (in Italian "risparmiare") is a Furlan word that means "savings".

Version 2 is a local-first personal finance app for macOS. A Rust core keeps
the domain rules and a SQLite file where every change is a command appended
to a per-vault log; the state tables are a projection of that log. The macOS
app (SwiftUI) talks to the core in-process through UniFFI and never touches
SQL. A small sync server, built on the same core, shares vaults between
accounts and Macs.

Version 1 (Rust engine, HTTP server, Telegram bot, terminal UI) lives at tag
`v0.93.0`.

## Install

Server and app share one version: a release tag `vX.Y.Z` names both. Upgrade
the server before the apps (`docs/DEPLOY.md` §6 and, version by version, §8).

### Server

The release image, for linux/amd64 and linux/arm64, is
`ghcr.io/oghma/sparagne-server:<version>`. On the host:

```sh
cd server/deploy && cp .env.example .env   # set DOMAIN and SPARAGNE_VERSION
docker compose up -d                       # the server, Caddy, a daily backup
```

`gh attestation verify oci://ghcr.io/oghma/sparagne-server:<version> --repo
Oghma/Sparagne` checks that an image was built by this repository's release
workflow. `docs/DEPLOY.md` starts with a quick start and has the full setup (TLS
via Caddy, login limits, backups, upgrades, building the image from the sources).

Accounts can also be managed from the command line, which is the way to add
them once registration is closed: `sparagne-server user add <name>` and
`user passwd <name>` read the password from the first line of stdin
(`passwd` also logs the account out everywhere), `user list` prints every
account, `user revoke <name>` revokes its tokens; `invite list` and `invite
revoke <id>` do the same for the invites to vaults. They work on the data
directory of a running server, e.g.
`printf '%s\n' "$PW" | docker compose exec -T sparagne sparagne-server user add alice`.

### App

The app is built from the sources on the Mac that runs it (Apple silicon,
macOS 27). There is no download: without an Apple Developer ID, macOS would
stop a downloaded copy, while one built here needs no exception. It takes
Xcode 27, Rust through rustup (the version comes from `rust-toolchain.toml`)
and xcodegen (`brew install xcodegen`). From a release tag:

```sh
bash scripts/build-app.sh --install   # or without --install: dist/Sparagne.app
```

The build is signed ad hoc with the app sandbox, like a run from Xcode, so
both use the same database (below).

### First launch and account

The first launch asks for a vault and its first wallet; amounts are in euro, the
only currency for now. On a second Mac, or
when someone shared a vault with you, choose I Already Have an Account…
instead: once logged in, the account's vaults arrive by themselves and there
is nothing to create.

Without a server the app keeps everything on this Mac; the only thing it asks
of others is the prices of coins, ETFs and shares (Wealth, below), which
Settings turns off. To sync later, open Settings (⌘,) › Account & Server,
type the server's address (`https://…`; Test Connection asks its `/health`) and
log in, or make a new account, whose password is typed twice. There is no
recovery by mail: a lost password is replaced on the server with
`sparagne-server user passwd <name>` (above).

A vault is shared by its owner (Share… in the vault's menu) with a username
that already has an account on the same server. For one that has none the
sheet says so: that person makes an account first, or, with registration
closed, whoever runs the server adds it with `sparagne-server user add <name>`.

Or with a link, which needs no username and no account beforehand: Create Invite
Link, in the same sheet, makes one for an editor or a viewer, to send by any
channel. The other person pastes it (the whole message will do) in I Have an
Invite…, on the first launch or in Settings › Account & Server, sees which vault
it is, who invites and on which server, then makes an account or logs in, and the
vault arrives. The server's address is in the link. An invite works once, for
three days, for anyone who has the link; the sheet lists the ones waiting, which
can be cancelled, and who used the others. It makes accounts even with
registration closed, unless the server says otherwise
(`SPARAGNE_INVITE_REGISTRATION`, `docs/DEPLOY.md` §2.2). The link is made to be
pasted: opened in a browser, it shows a page that says so.

## Layout

| Path | What |
|---|---|
| `core/` | Rust crate: domain, commands, log, projection, queries, quick-add |
| `apple/` | Swift package generated from the core and the macOS app |
| `server/` | sync server |
| `docs/` | how to deploy the server (`DEPLOY.md`) |

## Build

```sh
cargo test
cargo clippy --workspace --all-targets
```

### Summary

The Riepilogo tab (⌘1) is the year at a glance, up to the month on screen:
a strip of what needs doing (recurring periods to decide, an allocation
period waiting, rows without a category; a click opens the tab that deals
with it), two rows of cards, the year so far over the month on screen
(income, expenses, savings and the savings rate in both, the year's rate
with the last twelve months' under it and each month's figure with the
month before's; the year's row ends with the months of autonomy, the total
over the average month of expenses of the last twelve finished months, the
month's with the fixed costs the recurring expenses commit), a card per
flow (its balance at the end of the month, what came in and went out in
the month, moves between flows included, and the bar of its cap: the capped
flows still filling first, then the open ones and the full ones;
Unallocated has none), the month-by-month table (with a column per
person), the people
and the flows of the year (what came into each and went out, moves
between flows included), income and expenses and the cash fund as charts,
the year's expenses by category beside its ten heaviest (a click opens the
row in the Mastro), and a months × categories grid. Every flow's
expenses are expenses of the month, whatever its cap. Only the month today
falls in is drawn as still going, its last segment dashed and the cash fund
projected to December at the pace of the finished months; a past month is a
fact. The person filter sits in the top bar, and the person chosen there is
the Mastro's too. A vault with nothing recorded yet but its wallets' opening
balances shows the first steps instead (record an expense, import a
statement, create the flows, connect a server), until the first row arrives.
After the two charts a Cash flow card draws the period as a Sankey: income by
category flows into the income of the month or the year, then into what each
flow spent and the savings (or, when more went out than came in, the part
taken from the balance), then into the categories each flow paid. Moves
between flows are not in it, only who spent; a Month | Year switch picks the
period, and it follows the person filter.

### Quick add, commands and shortcuts

File › Quick Add… (⌘K) takes a whole transaction as one line, and no symbol
has to be remembered: type the amount and what it was, and pick the rest.
Under the line, Expense | Income | Refund | Transfer between wallets |
Transfer between flows sets the kind (↑ and ↓ do too), and a control per field
(category, wallet, flow, person and day, or the two ends of a transfer) shows
what the line says, or in grey what will be written if it says nothing, and
opens the vault's own names or the last days and a calendar. Each pick writes
its symbol in the line, which is what ↩ records, and typing the symbol moves
the control: `-12.50 pizza #food @cash >groceries` is the same row either way.
`+` makes it an income and `r` a refund, or a word does, in English or in
Italian whatever the app's language: `expense`, `income`, `refund`, `spesa` or
`uscita`, `entrata`, `rimborso`, then a space and the amount (`refund 20
shoes`). A sign that says another kind (`income -12`) is refused, and picking
another kind changes a word for a word. `!name` says who it is for, a day
(`5/9`, `yesterday`, `-3d`) dates it, and `tw>` and `tf>` move money between
two wallets or two flows; the tooltip of each control names its symbol. The
Mastro's date cell reads the same days, and there a number alone (`29`) is a
day of the month on screen, `29/8` one of its year. A name
with spaces is written with a word only it has, or whole with dashes for the
spaces (`@conto-corrente`, as in `#spesa-casa`): a whole name wins over a
longer one that holds it.

An unfinished line says what it is waiting for, one that cannot be read how to
write it. The `?` beside the field lists every marker and word with an example,
and stays open or closed as it was left. File › Command Palette… (⇧⌘P), or a `>`
at the start of the line, lists the app's commands; a vault that is only read
has the palette and no quick add.

The `?` in the top bar, or Help › Shortcuts and Syntax (⌘?), opens the Help
page: what each tab is for and the first thing to do there, starting from the
tab on screen, then the quick-add grammar and every shortcut. The gear beside
it opens Settings (⌘,). Show Deleted is ⌥⌘V, Export CSV ⌥⌘E and Show Wallet
Column ⌥⌘C, so that ⇧⌘V, ⌘E and ⇧⌘W keep what they mean to text fields and
windows.

### Settings

Settings (⌘,, or the gear in the top bar) has five panes, each choice with a
line on what it does; they belong to this Mac and are kept between launches.

- **General**: the tab the app opens on; whether quick add shows its list of
  symbols; the wallet a new entry of the open vault lands on when it names
  none, the last one used or always the same; and for the Mastro how far a
  search looks to start with (month, year, all) and whether deleted entries,
  transfers and the wallet column show (the same three as in the menus).
- **Appearance**: the text size (Small, Default, Large, Larger), which scales
  every font of the app and the rows, columns and sheets that hold it.
- **Reminders** and **Backups**: below.
- **Account & Server**: the server's address, the account, the state of the
  sync, and, logged out, the name the rows are signed with.

The rest of the appearance follows System
Settings › Accessibility › Display: Reduce Motion stops the toasts sliding,
Increase Contrast brightens the lines and the secondary text, and
Differentiate Without Color gives the sync states, the lines of the charts
and a recurring entry with no wallet a shape or a mark besides their color.

The Dock icon counts the recurring periods and the allocations waiting for a
decision in every vault of this Mac that you may write to. Notifications, off
until turned on in Settings, arrive at 9 on the days something falls due, one a
day with how many. The installments of savings plans (Wealth, below) count in
both; the pill in the top bar stays with the recurring periods. Sparagne leaves
the next 60 days' with macOS, which delivers them with the app closed too, and
redoes the list whenever what is due changes; left closed for longer than that,
it has none left until it is opened again. If macOS no longer lets Sparagne
notify, it leaves none and Settings says so, with a button to that page of
System Settings.

### Window

The window narrows to 900 points at the default text size, about half a
large display in Split View. Under 1176 points the panel at the right of a
tab (the Mastro's figures, the inspectors) folds behind a handle at the
window's edge, which opens it over the sheet, and picking a row opens it
too; the Setup's columns and the Riepilogo's paired cards stack, and the top
and bottom bars drop the words they can do without.

Whatever does not say it in words explains itself on hover, and to VoiceOver
as a hint: the column headings (what a column holds and what can be typed in
its cells), the marks and tags, the switches, the filters and the icon
buttons, with the shortcut where there is one.

### Allocation plan

The Riparto tab (⌘4) shares out the incomes that reached Unallocated among
the flows, once per period of a schedule (usually monthly). A plan is an
ordered list of lines, each a flow with a fixed amount, a percentage of
the total or whatever fills it up to its cap; the order is the priority when
the total runs short. Nothing moves by itself: when a period is due the tab
shows what each line would get, and you share it out (one transfer per
flow), skip the period, or reopen the latest decision to undo it. The
tabs are Riepilogo (⌘1), Mastro (⌘2), Ricorrenze (⌘3), Riparto (⌘4),
Patrimonio (⌘5) and Setup (⌘6). The plan lives in the vault, so every member sees it and a
period is decided once; before creating one, upgrade every Mac that syncs
(`docs/DEPLOY.md` §8.3). An income counts in one period only: edited or
deleted after its period was shared out, it is not shared again; reopen the
period to redo it.

For a one-off share, Move Between Flows… (Sposta… in the Riparto tab's
top bar, the Vault menu or the palette) moves money from one flow, Unallocated by
default, into several at once: one transfer per line, with the same date and
note, sent all together or not at all (on a shared vault the server still
judges each transfer on its own). A line over its flow's cap, or a
source that would go below zero when it may not, keeps it from moving;
Unallocated below zero is only pointed out. The balances are those of the
date chosen: a move dated in the past can take only what the source held
that day and still holds at its lowest afterwards, so money that came in
later is not there to move, and the sheet names the day of that lowest
point. It decides no period and leaves
the plan as it is. Each transfer is an ordinary ledger row, the same as
`tf> 500 >unallocated >emergenze` typed in the quick-add line. A toast
undoes the whole move for eight seconds, and ⌘Z after that: its transfers are
deleted together.

The same sheet moves money between wallets: its Between switch (or Move
Between Wallets… in the Vault menu and the palette) turns it to the wallets,
the first one the source, Conto into Contanti for a withdrawal. A wallet has
no cap and may go below zero, which is only pointed out, and the flows stay
as they are: the money changes wallet, not flow. The balances are again
those of the date chosen.

### Recurring refunds and transfers

A template in Ricorrenze can be an expense, an income, a **refund** (money that
comes back against a category, such as an employer paying a train pass back
every month) or a **transfer** between two wallets (a standing withdrawal or
a monthly saving). A refund is recorded as an ordinary refund row and lowers
the fixed costs and the month's expenses; a transfer has a source and a
destination wallet and no envelope, category or person, and counts as neither
income nor expense. A due period records the template's amount or the one
typed, in the Ricorrenze tab or from the Mastro's due rows (a transfer there
shows only with the Transfers chip on). The kind of a template can be changed
with Change to… as before, now among the four; a template becomes a transfer
from its own wallet. These kinds are new commands:
upgrade every Mac that syncs before creating one (`docs/DEPLOY.md` §8.5).

### Wealth

The Patrimonio tab (⌘5) sets the wallets' money against what the loans and
mortgages still owe, as of today (it ignores the month on screen; the person
control narrows it to one person's part). The cards: the liquidity, the sum of
the wallets' balances; the investments, when there are any, with what was paid
and the gain or loss; the remaining debt, the residual of every running loan;
and the net worth: the liquidity minus the debts that are not on a home (the
«liquido» line under the card), plus each home's equity and the investments.
Below, the homes table, the investments table, the loans table (name,
installment, TAN, progress, remaining debt, end; the paid-off ones tagged, the
archived ones last) and an inspector for the one selected: for an investment its
purchases, sales and savings plan (below), for a loan with its terms,
TAEG, what has been repaid, the interest paid and still to pay, the total cost,
the residual-debt chart, its events and the full amortization schedule.

A **home** has a name, the deed price (the price on the deed and nothing else:
no notary, agency or taxes), the deed date and who it belongs to. Its value
is that fixed price from the deed date on; the net worth never follows the
market. Its equity is the price minus the residual debt of the loans on it,
and may be negative, which is shown and not clamped. Several loans may be on
one home; archiving the home takes it out of the net worth and its loans fall
back to counting as plain debt, and restoring it puts it back.

An **investment** is an ETF, a crypto or anything else held at a broker or in a
wallet of one's own: a name, how many (exactly, up to twelve decimals), the price
of one, optionally the ISIN or the symbol and what was paid, and who owns it. It
counts in the net worth at the quantity times the last price; the gain or loss is
that value less what was paid, for those where it is known. Archive one that was
sold. Like a home, it lives in Patrimonio alone: **buying is no movement in the
Mastro**. Money moved to the broker is still in the balance of its wallet until
an expense takes it out, and until then it counts twice.

**Purchases and sales** go in one by one from the inspector of the selected
investment (Add a purchase or a sale…): the day, how many, the total or the
price of one, a fee, a note. Type the total or the price and the other is
worked out: a total to the nearest cent, a price to twelve decimals. What was
typed is what is kept. From then on the quantity and what was paid follow from
them and are no longer typed in the sheet. The totals typed when the investment
was made stay as what was **already held** before the first of them, on a line
of its own that can be changed or removed; or leave the quantity empty when
making it and write every purchase. What was paid is at the **average cost**: a
purchase adds its total and its fee, a sale takes away its share of the cost,
and what it brought in over that, fee off, shows beside it and as «From sales»
(Dalle vendite). On one day the purchases count before the sales. A sale of
more than was held on its day is refused, and so is changing or removing a
purchase that a later sale needs.

A **savings plan** (piano di accumulo, PAC) says what the broker buys by
itself: an amount in euros, a day of the month (the last one, in a shorter
month), a start and, if there is one, an end. Sparagne buys nothing and records
nothing by itself: on its day the installment waits, on the row of the
investment, on the card, on the tab, among the things to do of the Riepilogo,
on the Dock icon and in the notification at 9. Confirm… (Conferma…) lists the
ones that wait, each with the plan's amount and the quantity it bought at the
price of that day, or of the first day after with one if the market was closed,
which it says. That quantity is an estimate: put the broker's in its place,
leave out what it did not make, and confirm them all in one go or skip them.
Where the price is typed by hand, the service does not answer or Automatic
prices is off, the quantity is left to type. A purchase confirmed has the
plan's day; remove it and the installment waits again. One skipped can be asked
for again from the inspector. Pause has nothing fall due until Resume, which
skips the installments of the pause; what waited before it still waits. An
installment is decided once per month, so moving the plan's day asks for no
month twice.

There are three ways to price one:

- **A crypto, by itself.** In the sheet, Look up (Cerca) finds the coins with
  that symbol on CoinGecko; choose the right one.
- **An ETF, a fund or a share, by itself.** Type its ISIN, its symbol or both
  and press Look up: Yahoo Finance gives the listings it knows, each with its
  exchange and currency, the ones in euros first; choose one. Only a listing in
  EUR is taken (Xetra `.DE`, Milan `.MI`, Amsterdam `.AS`…), since nothing here
  converts. If none comes, look up the symbol of one, like `VWCE.DE`. A position
  with an ISIN and no listing has a small link beside its date.
- **By hand**, everything else, or anything after Unlink (Scollega): type the
  price again when it should be up to date.

The prices that come by themselves arrive the first time Patrimonio is opened
each day, or with Update prices (Aggiorna prezzi). A coin's is dated today, a
listing's on its market's last day: Friday's at the weekend. If a service does
not answer the last price stays, with its date, and the tab says so. A date is
marked once it is old: after two days for a coin, six for a listing, thirty for
a price typed by hand. One price is kept per investment per day, the last one
written: a price typed today stands until the next day's, unless Update prices
brings another for today. For one that comes by itself nothing is written when
the value did not move, unless the one kept is two days old.

What leaves the Mac is, to CoinGecko (`api.coingecko.com`), the ids of the
coins; to Yahoo Finance (`query1.finance.yahoo.com`), the symbols of the
listings chosen; and to either the words of a Look up (the ISIN and the symbol,
or without them the name). Opening the list of a savings plan's installments
also sends the coin or the symbol and the days asked for. Never how many, nor
how much. Settings › General › Investments has one switch, Automatic prices
(Prezzi automatici), for both services: off, nothing is sent by itself, neither
each day nor for a savings plan's installments. Only a click sends something
then: Update prices, Look up, or Ask for the price (Chiedi il prezzo) in the
list of installments, which asks for that list alone. Yahoo's addresses are
public but not an official service: they may stop answering, and then those
prices are typed by hand.

**Owners** are shares in percent that add up to 100, for a home, an investment
and a loan that is on no home («Intestato a»). A loan on a home takes the
home's owners. A loan made before owners existed belongs to whoever created it,
marked «da confermare» until someone sets it. Under the person control the
cards, the homes and the loans show that person's part: the liquidity is their
own (what the Riepilogo's totals give, transfers included), and their parts, in
whole cents with the leftover cents going by largest remainder, add up to the
household's figures exactly.

A loan is entered with the amount, the TAN or the TAEG, the duration, the
first installment's date, and the installment either worked out or typed as
the contract has it: with the amount and the duration, the contract's
installment gives the rate. An installment above the formula's ends the loan
sooner (the last one is smaller); one below it leaves a final balloon
installment, pointed out in a warning. The amortization is French: constant
installment, interest on the remaining debt at the TAN over twelve, rounded
to the cent at every installment, the last one settling the residual. The
schedule is worked out again every time it is read, in integers, from the
terms and the events, so correcting a term or adding a past event redraws it
and every device draws the same one.

Two kinds of event change it. A rate change applies to the installments
falling due after its date, with the installment worked out again or the one
in the bank's letter. An early repayment cuts the debt and either keeps the
installment and ends sooner (shorten) or keeps the end and lowers the
installment (lower), with a penalty if there is one; a repayment above the
debt is cut to the debt, which closes the loan. The sheet can record the
payment in the ledger as an expense, penalty included. Warnings (an
installment that does not cover the interest, a balloon, an event after the
end) never refuse anything: they depend on the schedule, which depends on the
order of the events.

Fees are contractual: upfront ones (application, survey, substitute tax) and
one paid with every installment. The TAEG follows EU Directive 2008/48: a
standard year of twelve equal months, the rate held for the whole loan,
counting interest and those fees but not the notary's; the rate comes from
the TAN. Typing only the TAEG gives the TAN back as an estimate: exact with
no fees, otherwise it overstates the installment. The total cost, on the
other hand, comes from the real schedule, events included.

A loan can be paid by one or several recurring entries (**«Chi paga le
rate»**), created from the loan form or taken from existing ones (a mortgage
already in Ricorrenze). Each payer has a part of the installment: a
percentage, a fixed amount, or the rest of what the others leave. A couple
that pays a mortgage from two accounts, one a fixed 790,00 on the 16th and
the other whatever is left on the 5th, has two templates: with an
installment of 1.010,20 the parts are 790,00 and 220,20, and when the rate
changes only the rest moves. Percentages that leave no rest must add up to
100. A payer that is alone takes the whole installment. Each template is
recorded at its part of the schedule's amount for that due date, the fee
included, whichever way it is confirmed (Ricorrenze, the Mastro's due rows,
Register All), so a rate change reaches the ledger; every template keeps its
current part and the last due date, updated with every change to the loan
(an amount typed by hand on the template is overwritten as soon as it is
linked or made, and kept at the schedule's part from then on). A payer's
template must be a monthly expense (every month, interval 1), on any day,
and cannot change kind while it pays. A fixed part above the installment is
cut to it and pointed out in a warning. «Chi paga» and «Intestato a» are
two different splits of the same loan: the first says whose account the
installments leave, the second whose debt it is. The progress is by date,
since the bank debits by itself and installments from before Sparagne count;
"recorded X of Y" next to it checks the ledger, counting by month, per payer.
An installment deleted is no longer counted there, and one restored is again.
Because the commands are new, upgrade every Mac that syncs before creating a
loan or recording a linked installment (`docs/DEPLOY.md` §8.4), and again
before the homes, the owners and the payers (§8.5).

⌘Z takes back whatever is done to a loan, a home or an investment (deleting one
included), each as a whole: a new one, an edit (terms, payers and their
templates, home, owners), a purchase or a sale added, changed or removed, a
savings plan set up, changed, paused, resumed or removed, installments
confirmed or skipped, an event added or removed (with the expense recorded for
an early repayment), an archiving and a restoring. If any of it was changed
again since, here or on another Mac, it says so and changes nothing; so it does
for a new loan or an event once an installment was recorded or skipped after
it. A template made with a loan is archived rather than deleted. Not taken
back: letting go of an archived payer or an archived home, which cannot be
linked again, the owners given to a loan as it leaves its home, and the prices
that come by themselves. Every Mac must run the new version first
(`docs/DEPLOY.md` §8.7), and again before the first investment, purchase or
savings plan (§8.9).

Limits: monthly installments only; French amortization only (no Italian or
German schedules); the disbursement is not recorded (a mortgage goes to the
seller, a loan to the shop); interest is not pro rata between due dates, so an
early repayment takes effect at the next installment; a home stays at its deed
price; an investment is in euros, has no dividends, splits, or chart of its
own, and reads nothing from a broker, so a split is a change of quantity by
hand, and the price of a day before one comes already adjusted for it; what
sales made is at the average cost, not a tax figure; a savings plan is monthly
only, and a coin's price of a day goes back a year at most. A loan change that
records an expense or creates a template is sent as one batch, atomic on this
Mac only: if the server refuses one command of it (another member archived the
loan meanwhile), the others stay and the refused-changes list shows the refused
one, so the expense or the template may need removing by hand.

### Statements, full export and backup

File › Import Statement… (⇧⌘I), Import… in the Mastro's top bar, or the file
itself dropped on the window, reads a bank or card CSV (UTF-8, falling back
to Windows-1252/Latin-1). It recognises the built-in `card-transactions`
preset from the header, or reopens the mapping last used for the same vault
and header, with that import's wallet, flow and start day (two banks
exporting the same header share them, wallet included). For a bank it does
not know it guesses the date, amount and description columns from their names,
in Italian or English, and how they are written from their values: check them,
and change what is wrong (the date formats are shown as they would write a
date of the file). Amounts may have their thousands apart (`1.850,00`).
Amount in says whether the amount is in one column or, as
several Italian banks write it, in two (Dare and Avere, Uscite and Entrate,
Debit and Credit): money out goes out whatever its sign, and a row with an
amount in both or in neither is marked invalid. The columns only some banks have
(type, status, currency, account…) are under Advanced columns. Pick the
columns, the date and amount format, what each row type becomes (expense,
income, refund, transfer from or to another wallet, skip, by sign), the
statuses to skip, and the target wallet and flow. Description rules come
before the types: the first one whose text the bank's description holds, case
aside, decides the row's kind, category and a cleaner note, so
`PAGAMENTO POS; BAR CENTRALE MILANO` can become an expense under Bar noted
`Bar Centrale`. A start day leaves the older rows out; an entry typed into a
wallet also searched up to 3 days before it can still stand for one of the
file's first rows, while that wallet's older entries and its transfers from
before the start day never do.

The preview opens on the rows that need a decision: the ones that matched
something already in the vault, the transfers waiting for their other wallet
and the ones that cannot be read. The others are counted above them, ready or
left out, and one click shows every row. The "?" beside a row's status says
why it is marked so: what it matched, how many days apart and where. Each row
can be given another kind (a transfer names the other wallet), note, category
(prefilled from the vault's history) and flow, or be left out; its context
menu makes a description rule from it. A row with the same amount going the
same way as a transaction already in the vault (an expense for money out, an
income or a refund for money in), at most 3 days apart, in the statement's
wallet or in one ticked under "Duplicates also in" (chosen anew for every
file), is a possible duplicate and is not imported: the transaction found
stands for it. One found in another wallet, such as a spend typed by hand into
Cash, is moved into the statement's wallet or the row imported anyway; one in
the statement's wallet is kept or the row imported anyway. A wallet forgotten
under "Duplicates also in" cannot be made up for by importing the file again:
its rows are in by then. The review and the mapping page name the wallets
whose entries look like new rows of the file, never one a statement goes to,
with a button that ticks them, and the import asks before it writes while one
is left unticked. The other side of a transfer between two of your wallets,
already recorded from the other bank's statement or by hand, is recognised at
most 4 days apart and not imported twice; recorded as an income or expense
instead, it can be deleted and replaced by the transfer. That is the default
when the entry is at most a day apart, or up to four days when another bank's
export put it into a wallet statements go to (the app knows them from the
imports it remembers, so a bonifico that spans a weekend is replaced by
default once the receiving bank's export is in), never for an entry in a
wallet searched under "Duplicates also in" or dated before the start day. Any
matched row can be left out with its box, which writes and records nothing.
Near a file's first or last days, a match that another export's row already
stands for is more likely that row's neighbour: the row is imported by
default, and the review says so. A synced vault is synced before the preview
and again before the import; if the plan changed meanwhile, or the preview had
not caught up with the last change, nothing is written and the review says so.
Importing the same file again adds nothing.

An export holding every account of yours, as the BudgetBakers Wallet app
writes it (`;`, one row per movement with its `account`, its `type` saying
the way and a `transfer` flag), opens on the `Wallet (BudgetBakers)` preset.
The mapping page lists the accounts of the account column with their rows;
each goes to the file's wallet, to another wallet, or is left out, and the
choice is remembered with the import, those wallets then counting as wallets
statements go to. The two halves of a move between two accounts are paired,
at most a day apart: when both go to one wallet nothing is written, since the
money stays there; when they go to two, one transfer is written and the other
half reads as its pair. A half whose other half is not in the file is imported
as its type says, and the review notes it. Giving an account its own wallet
later leaves its rows already imported where they are, but a move between two
accounts that both went to Cash wrote nothing then, and read again it would
become a transfer between the new wallets, dated back among rows that stayed
in Cash: set the start day to the day the accounts get their own wallets.

Every rule the import follows, with its thresholds, and its known limits are
in [docs/STATEMENTS.md](docs/STATEMENTS.md).

File › Export All Transactions… writes every transaction of the vault as CSV,
voided rows and transfers included. File › Back Up Database… saves a
consistent copy, `Sparagne <date>.sqlite`. Both are also buttons of the Setup
tab's Vault card.

Sparagne also makes a backup by itself once a week, at a launch or at midnight
while it is open, and keeps the last four: `Sparagne auto <date>.sqlite`, in
the `Backups` folder beside the database (below). Settings turns it off, says
when the last one was made and why one failed. They are on the same disk as
the database, so they help against a mistake or a broken file, not against a
lost Mac: for that, save a copy elsewhere with Back Up Database…

File › Restore from Backup… puts one back, whole: every vault on this Mac, not
one of them. The file is checked first (a damaged one, another program's or
one written by a newer Sparagne is refused and nothing changes; an older one
is brought up to date; the panel opens on the automatic ones), then Sparagne says what is in it and asks. It quits
and opens again on the backup, and the database replaced is moved to
`Backups/Sparagne before restore <date> <time>.sqlite`, beside the new one: it
is a backup like any other, to go back to or to delete by hand. When the
database does not open at all, the window that says so has the same command.

If the backup cannot take the database's place, the old one is put back and
Sparagne opens on it and says so. If that fails too, it does not open at all
(the core would make a new, empty database): the window says where the old one
is, with buttons to see it in the Finder and to quit, and the next launch tries
again. A launch cut off in the middle of the swap is finished by the next one:
`restore-under-way.json`, beside the database, says how far it was meant to go.

A restore does not undo what a server has. The server keeps the whole history
of a synced vault, so at the next sync the restored copy sends what was still
waiting when the backup was made (the server recognises what it already got,
and nothing is written twice) and receives everything that came after,
changes made on this Mac included. A backup therefore brings back a vault that
never synced, or a database that broke; the entries never synced after the
backup are only in the database kept aside. A vault deleted on the server
goes again too, and one no longer shared comes back read-only.

The database lives in
`~/Library/Containers/it.oghma.sparagne/Data/Library/Application Support/Sparagne/`
for a signed (sandboxed) build and in `~/Library/Application Support/Sparagne/`
for an unsigned one; `lsof -p $(pgrep -x Sparagne) | grep sqlite` tells which.
