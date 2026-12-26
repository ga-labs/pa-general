# Working on the COC app

An iPad app for filling in Chain of Custody (COC) forms offline, and the tools around it. The rules in the
root `CLAUDE.md` apply here too. Paths and commands are from this folder, `coc-app`.

**Start here**
- `PLAN.md`: the design, what has been decided and why, and items pinned for later.
- `BUILD.md`: the order of work, who does what, and what is done. Tick steps off once their
  result has been checked.
- `README.md`: the Python tools, the package format and the send rules. `relay/README.md`: the AWS relay.

**Rules**
- `tools/coc_build.py` and `tools/coc_push.py` are frozen: bug fixes only. They are the reference for
  the Swift version and the fallback during the pilot. The Swift code keeps their names and rules.
- `private/` holds customers' COCs for local testing: never copy from it into tests, docs or golden files.
- `coc-schema.json` is the contract between the app, the tools and the configs. Change it and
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
swift test --package-path CocCore    # Mac
xcodebuild test -project CocApp/CocApp.xcodeproj -scheme CocApp -destination 'platform=iOS Simulator,name=iPad (A16)'    # Mac
python tools/make_golden.py --check    # after a config or script change: run it without --check, read the diff
python relay/test_relay.py    # needs relay/requirements-dev.txt
```
