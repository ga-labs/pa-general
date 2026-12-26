# Working in this repo

An iPad app for filling in Chain of Custody (COC) forms offline, and the tools around it.

**Start here**
- `coc-app/PLAN.md`: the design, what has been decided and why, and items pinned for later.
- `coc-app/BUILD.md`: the order of work, who does what, and what is done. Tick steps off once their
  result has been checked.
- `README.md`: the Python tools, the package format and the send rules. `relay/README.md`: the AWS relay.

**Rules**
- Use American English spelling everywhere: code, names, UI text, docs and commit messages
  (enrollment, canceled, behavior, recognize). Leave third-party code and QBench field names alone.
- `tools/coc_build.py` and `tools/coc_push.py` are frozen: bug fixes only. They are the reference for
  the Swift version and the fallback during the pilot. The Swift code keeps their names and rules.
- `private/` holds customer data and credentials. It is git-ignored: never commit it, and never copy
  its contents into tests, docs or golden files. Test data is made up.
- Only write to QBench sandboxes, and ask first. Never write to MA without being told which order to use.
- `coc-app/coc-schema.json` is the contract between the app, the tools and the configs. Change it and
  its users together.
- The Python tools use only the standard library, except the relay tests and AWS admin tools
  (`relay/requirements-dev.txt`).

**Tests** (each is a plain script; run them all after a change)

```
python tools/test_coc_build.py
python tools/test_coc_push.py
python tools/test_coc_hash.py
python tools/test_config.py
python tools/test_coc.py
swift test --package-path coc-app/CocCore    # Mac
xcodebuild test -project coc-app/CocApp/CocApp.xcodeproj -scheme CocApp -destination 'platform=iOS Simulator,name=iPad (A16)'    # Mac
python tools/make_golden.py --check    # after a config or script change: run it without --check, read the diff
python relay/test_relay.py    # needs relay/requirements-dev.txt
```
