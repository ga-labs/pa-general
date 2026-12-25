# Golden files

What the Python reference scripts do with made-up orders. The Swift tests compare against these.
Don't edit the JSON by hand: change `tools/make_golden.py`, run it, and read the diff. Run it after a
config change too; `python tools/make_golden.py --check` says whether the files are up to date.

| Files | What they are |
|---|---|
| `config/<location>.json` | The config as the relay serves it: `config/*.json` without the notes, with a `config_version`. |
| `build/<case>/order.json`, `customer.json`, `contacts.json` | What the relay returns (contacts: the list inside `data`). No customer or contacts file means there was none. |
| `build/<case>/document.json` | The document `coc_build.py` makes from them. |
| `build/<case>/expected.json` | Which config to use, and the builder's warnings. |
| `push/<case>/package.json` | The package on the iPad before Send. |
| `push/<case>/order.json` | The order in QBench at that moment. |
| `push/<case>/expected.json` | `dry_run`: the planned calls. `send`: the calls a real send makes, with their values, and `sync` afterwards. |

## Comparing

- **Documents:** ignore `generated_at` and `source.builder`. Everything else must be equal.
- **Calls:** `planned` and `calls` must match, in order. Existing samples go in the order of
  `state.samples`, so a plain Swift `Dictionary` won't do; `OrderedMap` keeps it.
- **Messages** (`problems`, `conflicts`, `errors`, `notes`, `warnings`): same ones, in any order. The wording
  may differ, because the reference prints values the Python way (`None`, `'four'`).
- **Created ids:** in `send`, the fake QBench numbers new samples and tests from 200001, one sequence for both.
- **Hashes** in signatures and `document_hash` are real, computed by `tools/coc_hash.py` for the package as it is.

## Easy to get wrong in Swift

- **Whole-number decimals:** QBench's `5.0` must become `"5.0"` and `5` must become `"5"`. A JSON decoder that
  tries `Int` first turns both into `5`, and Send would then see an edit or a conflict that isn't there.
- **Line endings:** `"\r\n"` is one `Character` in Swift, so splitting an address on `"\n"` misses it.
- **Contact order:** by lowercased last name, then first name, comparing code points (`Zed` before `Évrard`).
  Contacts with the same name keep QBench's order, which Swift's `sort` doesn't promise.
- **Clearing a field:** a cleared text is sent as `null`, a checkbox as `false`, a multi-select as `[]`. The `null`
  has to be in the request; Swift's synthesized `Encodable` leaves nil values out.
- **Unknown keys:** `push/ny-newer-app` has extra keys (`zz_new`) at most levels. Saving must keep them.
- **Dry run:** must not change the package. `coc_push.py` has a harmless slip here: in
  `ma-resend-after-lost-create` its dry run sets `sync.new_sample_ids` in memory, though it never saves it.
- **Counting:** `coc_push.py` counts a sample update in `done.samples_updated` even when QBench turned it down,
  so its status can say `partial` when nothing was sent. `Pusher` doesn't.
