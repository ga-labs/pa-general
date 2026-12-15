# QBench test creator

A local web page that looks up a QBench order, adds tests to one of its samples, and lists the new
test IDs with a CSV download. Needs Python 3.10 or later and nothing else.

Run it against the PA sandbox, then open http://localhost:8765:

```powershell
python app.py --env ../private/pa-sandbox.env
```

The credentials file is git-ignored, so on a new computer create it first, with these lines:

```
QBENCH_BASE_URL="https://ga-pa-sandbox.qbench.net"
QBENCH_CLIENT_ID="<client id>"
QBENCH_CLIENT_SECRET="<client secret>"
```

For the NY sandbox use `../private/sandbox.env`; for another lab, make a file like the one above. **Create tests makes real tests in whichever QBench is named at the top
right of the page**, and the app can't delete them.

Try it without QBench (look up order 100 at http://localhost:8766):

```powershell
python fake_qbench.py
```

Run the checks:

```powershell
python test_app.py
```

## How it behaves

- The search takes QBench's numeric order ID, not the formatted number (`17302`, not `VGCC17302`).
- Tests are created one at a time. If one fails, the rest aren't attempted, and the IDs already
  created stay in the list.
- If QBench doesn't answer, or returns a server error, the page warns that a test may have been
  created anyway. It's never retried automatically, because that could create a duplicate.
- The list of created tests lasts until the browser tab is closed. Download the CSV before then.
