# Contributing

Bug reports and small, focused changes are welcome. By submitting a change you accept section 4 of [LICENSE.md](LICENSE.md).

1. `./build.sh test` builds everything and runs all tests without installing.
2. Text shown to the user is written in English inside `L("…")`, with a Dutch translation in `nl.lproj/Localizable.strings`. `python3 translations.py check` finds missing ones; `python3 translations.py list` shows text that is not wrapped. The engine has its few texts in `l("Dutch", "English")`.
3. A new language is a new `<language>.lproj` folder, plus its code in `Info.plist` and `translations.py`.

Want to add something the assistant can do? You probably do not need to change the app: [build a tool](docs/TOOLS.md).

## Rules of the house

- Nothing leaves the Mac without the user turning it on.
- The assistant asks before it changes anything. New tools that change something need `ask_approval` in `engine/src/tools.rs`, and a right in `group`.
- No background work while nothing is visible.
- No new dependency for something macOS already does.

## Sprint workflow

Follow [AGENTS.md](AGENTS.md) and [the sprint plan](docs/SPRINTS.md). Use one issue and small reviewable commits, record exact test evidence and update the status ledger. New product-direction policies do not change the existing runtime until implemented and tested. Keep platform-specific dependencies behind adapters where practical; do not make the beta require new infrastructure.
