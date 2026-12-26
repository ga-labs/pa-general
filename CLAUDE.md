# Working in this repo

Tools and AWS functions around QBench. Each project has its own folder, with its own docs, tests and AWS stack.
Read the `CLAUDE.md` or `README.md` in a project's folder before working on it. `README.md` lists them.

**Rules for every project**
- Use American English spelling everywhere: code, names, UI text, docs and commit messages
  (enrollment, canceled, behavior, recognize). Leave third-party code and QBench field names alone.
- `private/` folders hold customer data and credentials. They are git-ignored: never commit them, and never copy
  their contents into tests, docs or golden files. Test data is made up.
- Only write to QBench sandboxes, and ask first. Never write to MA without being told which order to use.
- Keep a project's files in its own folder. Only code that more than one project uses goes in `shared/`.

**After a change in `shared/`,** run the tests of every project that uses it: `coc-app/CLAUDE.md` lists the COC app's,
and `python parsing-test-tool/test_app.py` has the test tool's. The COC relay must be built and deployed again to get it.
