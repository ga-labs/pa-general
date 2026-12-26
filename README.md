# pa-general

Tools and AWS functions around QBench. Each project has its own folder.

| Folder | What it is |
|---|---|
| `coc-app/` | The iPad app for filling in Chain of Custody forms offline, with its AWS relay, location configs and Python tools. Start with its `README.md`. |
| `parsing-test-tool/` | A local web page that adds tests to a sample in a QBench order. |
| `shared/` | What more than one project uses: the QBench API client (`qbench_client.py`), a read-only connection check (`qbench_check.py`) and QBench's API description (`swagger.json`). |
| `private/` | QBench credentials (`.env` files). Git-ignored. Customer data goes in the project's own `private/`. |

## Adding a project

Give it a folder of its own with its code, tests, `README.md` and, for a Lambda, its own `template.yaml` and AWS stack.
Deploy workflows go in `.github/workflows/`, one per project, run by changes in that folder or in `shared/`.
There are none yet.

Check a QBench connection (changes nothing):

```powershell
python shared/qbench_check.py --env private/sandbox.env
```
