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

## Portable version (sandbox only)

Builds one Windows `.exe` with the sandbox credentials inside. It needs no Python or other files:

```powershell
python build.py --env ../private/pa-sandbox.env
```

It asks you to choose a password of 12 characters or more, then writes
`dist/qbench-test-creator.exe`. Double-click it, and the page opens and asks for the password.
Close its window to stop it.

- The password encrypts the credentials, so a copied `.exe` is no use without it. Someone with the
  file can keep guessing, though, so choose a long password and send it separately from the app.
- Anyone who has both can get at the credentials. To cut off access, delete the API client in QBench.
- To change the password or credentials, build again. The old `.exe` works until its API client is deleted.
- `build.py` refuses any QBench address that isn't a sandbox.

## Testing the app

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
- Orders are read with one v1 call. All the tests for a click are created with one v2 call
  (`POST /qbench/api/v2/tests`), and the page then shows them without reloading the order.
- A failed create is never retried automatically, because that could make duplicates. Instead the
  page reloads the order, and adds any new tests it finds to the list.
- The list of created tests lasts until the browser tab is closed. Download the CSV before then.
