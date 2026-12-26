# Chain of Custody: offline iPad workflow on QBench

The iPad app downloads one order's Chain of Custody (COC) from QBench while it has a
connection. It's then filled in with no internet: choose the contact, tick assay columns, add
samples, collect signatures. Once service is back, the user taps **Send** to push everything to
the order, creating the tests and any new samples. Nothing is sent automatically. Everything lives
in one package file on the iPad. The file is kept after sending, so it can be re-sent if a
transmission fails.

```
            online                        offline                         online again
QBench ── coc_build.py ──► package ──► filled in on iPad ──► package ── coc_push.py ──► QBench
 v1 order (1 GET)        document      contact, ticks,        state      re-reads order, then:
 v2 customer + contacts  + state       new samples,           + sync     order fields, sample edits,
 config/<location>.json  + sync        signatures             log        new samples, tests
```

Everything for the app is in this folder, `coc-app`. Run the commands from here. The QBench client is shared with
other projects, so it's in `../shared/`; credentials are in `../private/`.

## Files

| File | What it is |
|---|---|
| `tools/coc_build.py` | Builds the COC document for one order from the API (or from saved responses). Add `--package` for the file the app keeps. |
| `tools/coc_push.py` | Sends a package back to its order. Re-sending is safe: progress is saved into the package after every call. |
| `tools/coc_hash.py` | Checks whether a package was changed after it was signed or finalized. |
| `../shared/qbench_client.py` | Shared API client: sign-in, the v1/v2 reads and the v1 writes. |
| `config/ma.json` | Location config for Green Analytics MA: form details, assay columns, what each tick creates, which fields are read and which get written back. |
| `config/ny-sandbox.json` | Location config for the NY QBench sandbox (built from its API, with PA's form for trying the app). |
| `../shared/qbench_check.py` | Read-only connection check: signs in, lists assays, optionally summarizes an order or reads a kvstore entry. |
| `coc-schema.json` | Data contract: `CocDocument`, `CocPackage`, `CocState` (the iPad's edits) and `Sync` (the send log). |
| `CocCore/` | The Swift package the iPad app is built on: package files, downloading an order through the relay, storing packages on the iPad, signing and finalizing, the PDF, sending, and the archive. `coc-smoke` in it tries the deployed relay with that code. |
| `CocApp/` | The iPad app. Open `CocApp.xcodeproj` in Xcode; new files in its `CocApp` folder are picked up by themselves. |
| `qbench/ma-coc-fixed.jinja2` | The MA COC print template with the review fixes. The original is `qbench/ma-coc.jinja2`. |
| `../shared/swagger.json` | The OpenAPI description of QBench's API, for reference. |
| `tools/coc_config.py` | Checks the location configs, and publishes one to AWS for the iPads. |
| `tools/coc_device.py` | Enrolls, blocks and lists iPads. |
| `relay/` | The AWS relay between the iPad app and QBench (see `relay/README.md`). |
| `tools/test_*.py` | Checks for the builder, the push (against an in-memory fake QBench), the hashes, the location configs and the print template. |
| `tools/make_golden.py` | Makes the golden files the Swift tests compare against, by running the builder and the push on made-up orders. |
| `private/` | Real API responses and packages for local testing. Git-ignored, like `*.pdf`, because they hold customer data. |

## Running it

Set your QBench API credentials. One token works for v1 and v2. Either put them in a
git-ignored file such as `../private/sandbox.env` (`KEY=VALUE` lines) and add `--env ../private/sandbox.env`
to each command, or set environment variables:

```powershell
$env:QBENCH_BASE_URL = "https://yourlab.qbench.net"
```
```powershell
$env:QBENCH_CLIENT_ID = "<client id>"
```
```powershell
$env:QBENCH_CLIENT_SECRET = "<client secret>"
```

Download an order as a package:

```powershell
python tools/coc_build.py api --config config/ma.json --order 17302 --package --out private/coc-17302.package.json
```

See what a filled-in package would send, without changing anything:

```powershell
python tools/coc_push.py private/coc-17302.package.json --config config/ma.json --dry-run
```

Send it. Run the same command again to re-send:

```powershell
python tools/coc_push.py private/coc-17302.package.json --config config/ma.json
```

If an iPad can't send a COC, tap **Export Package** at the end of the form and AirDrop the file to a lab computer
(or save it in Files). Keep it in `private/` and send it the same way:

```powershell
python tools/coc_push.py private/coc-VGCC17302-20261225-101500.package.json --config config/ma.json --dry-run
```

The laptop doesn't attach the PDF, and the iPad doesn't know that the COC was sent. When the iPad works again, send it
there too: only the PDF is added. Don't send from both at the same time. Delete the file afterwards: it holds customer data.

Run the Python checks (the relay's needs `relay/requirements-dev.txt`; the Swift tests are in `CLAUDE.md`):

```powershell
python tools/test_coc_build.py; python tools/test_coc_push.py; python tools/test_coc_hash.py; python tools/test_config.py; python tools/test_coc.py; python tools/make_golden.py --check; python relay/test_relay.py
```

## The package (what the iPad stores)

- **`document`** is what was downloaded. It is never changed afterwards. It holds the order and
  samples, every customer contact (for the contact dropdown or autocomplete), and the assay columns.
  Tests aren't copied: they're added in the app. A 48-sample order comes to about 76 KB.
- **`state`** is what was done on the iPad: `contact_id`, edited `fields` (a missing field means
  "not edited"), and per-sample edits and `requested_columns`. It also holds `new_samples`
  (each with a local id and its METRC sample id), signatures, and `status` (draft or finalized).
- **`sync`** is what has been sent: the QBench ids of created samples and tests, and one record
  per attempt (result, counts, errors, conflicts, notes).

- **`config`** (packages made by the iPad app only) is the location config the order was downloaded
  with. The app's form and Send use only this copy. `coc_push.py` ignores it and uses `--config`.

The app should save the package after every edit, and keep it once it's sent. `sync.status`
tells it what to show next to the Send button: `not_sent`, `partial` (send again to finish),
`sent` or `sent_with_conflicts`.

## What a push does

1. **Re-reads the order** (one v1 GET) to see what QBench has now.
2. **Order fields:** sends the edited ones that have a QBench field (`writeback.order` in the
   config) as one `POST /order/{id}`. The chosen contact's email and phone go in the same call,
   to `contact_email` and `contact_phone` (`writeback.contact`; the mobile number is used when
   the contact has no phone). `contact_license` is left alone: QBench contacts have no license.
   Departure and arrival times, mileage, receiving details and verifier details have no QBench
   field, so they stay in the package and the signed form.
3. **Existing samples:** sends edited fields (`POST /sample/{id}`), converting values to what the
   API expects: `Yes` becomes true, and `Ethanol, Butane` becomes a list.
4. **New samples:** `POST /sample`, with `sample_type` and `description` filled from the config
   templates. A new sample whose METRC id is already on the order is reused, not created again.
5. **Tests:** for each ticked column, `POST /test` for each of the column's `create_assay_ids`
   that the sample doesn't already have.

**Safety rules**
- **Sending is manual.** A push runs only when the user taps Send (or runs `coc_push.py`). The
  app never sends on its own when the connection comes back, and it doesn't retry a failed send
  by itself: it shows the result and leaves the Send button there for a re-send. It may show
  that a connection is available and that the COC is waiting to be sent.
- **Re-sending is always safe.** Anything already in QBench is skipped, even when the earlier
  call's response was lost. A dropped connection stops the attempt, and a re-send picks up where it stopped.
- **No overwrites.** A value someone changed in QBench after the download is not overwritten. It's
  reported as a conflict, and the result is `sent_with_conflicts`.
- **Nothing is deleted.** Unticking a column that already has tests is reported, not undone.
- **Checks first.** A push is refused before any call if the COC isn't finalized, the chosen
  contact isn't one of the customer's contacts, a ticked column has no `create_assay_ids`, a new
  sample has no METRC id, or a number field isn't a number.

The push tests cover all of these against a fake QBench: drops before various calls, lost
responses for sample and test creation, a rejected value, edits in QBench made mid-way, and dry runs.

## Adding a location

Copy a config and change `location`, `lab`, `assay_columns`, `fields`, `writeback` and `form`. The code
stays the same. Run `python tools/test_config.py` afterwards: it checks that the blocks agree.
- `assay_columns`: from the location's kvstore (MA: `assay_tested`; NY: `test_layout_order` in
  "CoA Parameters & Settings"), in the order the form prints them.
- `fields`: which v1 order and sample fields the document copies. Locations differ a lot here.
- `writeback.contact`: where the chosen contact goes (MA: email and phone; NY: its id, to
  `requested_by_id`). Entries can say `"type": "integer"`.
- `writeback.new_sample_key`: the sample field that recognizes a new sample on re-send (MA:
  `metrc_sample_id`; NY: `package_id`). Every new sample must have it.
- `form`: the sections, fields and sample columns the app shows, with labels and input types.

## Open questions

- **What a tick creates.** The `create_assay_ids` in `config/ma.json` are the agreed working
  structure (Microbials 16, 19, 20, 22, 24, 25 and Terpenes 2 come from order VGCC17302). Fine-tune
  them for each location before production. Also decide whether tests should carry a panel id:
  that order's tests have panel 26 or 11.
- **NY contact isn't visible on the order page.** A push writes the chosen contact's id to
  `requested_by_id`. The value is saved correctly (the API links it to the contact), but the
  sandbox's order page doesn't show that field. Outstanding: decide whether to show it on the
  order layout, or to use another field such as `requested_for_id` (`writeback.contact` in
  `config/ny-sandbox.json`).
- **Contact license.** The order's `contact_license` isn't filled, because contacts have no
  license field. If it's needed, say where it should come from.
- **Form-only fields** (departure and arrival times, mileage, receiving and verifier details) can only be
  sent if matching additional fields are added in QBench.
- **Live test, NY sandbox (order 35):** an order update (`requested_by_id`, `special_instructions`),
  a sample update with no `description`, a new sample and 4 tests all went through, and a
  re-send made no calls. Not yet tested live against MA's additional fields (`agent1_name`,
  `metrc_sample_id` and so on).
- **NY config is for the sandbox only.** Its form is PA's (FRM-700-PA v.08), for trying the app out until
  there is a `config/pa.json`. The NY COC form hasn't been seen, so NY needs a config of its own.
  The sandbox's kvstore pairs assays 15-17 with Terpenes, Pesticides and Mycotoxins, but there they are
  microbial platings; the config puts them under Microbials.
- **Lab weight and initials** (GAMA Weight and GAMA Initials on the MA form) are to be new QBench sample
  fields, `lab_weight_g` (number) and `lab_initials` (text). Tested live in the NY sandbox
  (order 35, sample 203, 2026-12-24). Still to do: create them in MA and add them to `config/ma.json`.
- **Extraction solvents:** the choices in `config/ma.json` are placeholders (Solvent 1 to 3). Replace them
  before sending anything to MA.
- **Moisture (assay 7)** is on the test order, but the MA form has no column for it.
