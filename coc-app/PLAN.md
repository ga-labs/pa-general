# COC iPad app: build plan

Status: started 2026-12-03; the app now does the whole job in the NY sandbox, and the PA pilot is next. What is
done and what isn't: `BUILD.md`. Builds on `README.md`, `coc-app/coc-schema.json`,
`config/*.json` and the reference tools in `tools/`.

## What we're building

An internal iPad app that does what `coc_build.py` and `coc_push.py` do today, plus the form:

1. **Download** (online): pick a location and an order, pull it from QBench, save a package.
2. **Fill in** (offline): contact, order fields, per-sample edits, assay ticks, new samples,
   signatures, finalize.
3. **Send** (online, manual): one button, safe to press again, shows the result.

Download and Send go through a small AWS relay (section 5), so the QBench secret never sits on an
iPad. The package file format stays exactly as in `coc-schema.json`, so the Python tools and the app
can read each other's packages. That gives us a fallback: an iPad package can be sent with
`coc_push.py` from a laptop if the app's Send ever misbehaves.

## Decisions to settle first

### 1. App language and platform: native Swift / SwiftUI (decided)

| Option | For | Against |
|---|---|---|
| **SwiftUI, iPadOS 17+** (chosen) | Apple Pencil signatures (PencilKit), reliable local files with data protection, Keychain for credentials, MDM-managed config, no browser storage limits | Needs a Mac with Xcode to build and sign the app |
| Cross-platform (Flutter / React Native / .NET MAUI) | One codebase if Android is ever needed | Still needs a Mac to build for iPad; extra layer for Pencil, files and Keychain |
| Installable web app (PWA) | Can be built entirely on Windows | Safari can clear site storage; fragile for the only copy of signed custody records |

Losing a package before it is sent means losing a signed custody record, so local storage
reliability decides it: SwiftUI.

**All Swift work needs the Mac.** The download/send logic is in a plain Swift package without screens (`CocCore`),
but it uses Apple's CryptoKit for the hashes and CoreGraphics, CoreText and ImageIO for the PDF, so it doesn't
build on Windows. The Python tools and the relay do run there.

### 2. Download and Send in Swift (decided)

Swift becomes the only version of this logic. Until then the Python is the reference:
- **Now:** `coc_build.py` and `coc_push.py` are frozen (bug fixes only).
- **Build and pilot:** Swift is tested against them, and `coc_push.py` on a laptop is the fallback.
- **After the pilot**, once the app has sent real PA orders reliably: retire both scripts and their
  tests. `qbench_client.py` stays (the relay uses it), as does `coc_device.py`.

Port the reference logic one-to-one, keeping its names so the two stay easy to compare:

| Python | Swift (`CocCore`) | Notes |
|---|---|---|
| `qbench_client.QBench` | `RelayClient` | Same reads and writes, sent to the AWS relay with the device token (section 5); `URLSession`; `QBenchError(status:)` with `nil` = never reached |
| `coc_build.build_document`, `text()` | `DocumentBuilder` | Order/sample fields are location-specific, so they are `[String: String?]`, not fixed structs |
| `coc_push.new_package/save_package` | `PackageStore` | One file per package in Application Support; written to a temporary file, flushed, then renamed, as in Python; file protection `.complete` |
| `coc_push.Push`, `push()` | `Pusher` | Same order of steps, same three-way conflict rule, save after every successful write, same stop-vs-carry-on rule (no response / 5xx / 401 / 403 / 429 stops) |
| `to_api`, `field_spec`, `check_number` | `WritebackValue` | `text`, `number`, `bool`, `list`, `integer` |

Dry run comes along for free and drives a **"Review before sending"** screen listing the planned
calls, so the user sees what Send will do.

The Send button shows `sync.status`: `not_sent`, `sending` (treated as partial), `partial`
("Send again to finish"), `sent`, `sent_with_conflicts` (with the conflict list). A
connection-available banner (`NWPathMonitor`, not built) may say a COC is waiting; it never sends.

**Parity testing:**
- Port the scenarios in `tools/test_coc_build.py` and `tools/test_coc_push.py` to XCTest against
  a Swift `FakeQBench` (drops before calls, lost responses, rejected values, mid-way edits in
  QBench, dry runs).
- Golden files: run the Python builder on synthetic (non-customer) order responses, commit the
  outputs, and check the Swift builder produces the same document (ignoring `generated_at`).
- Cross-send: a package filled in by the app and sent by `coc_push.py --dry-run` must plan the
  same calls as the app's own dry run.

### 3. Form fields come from the config (new `form` block) (decided)

Today the config says *what is read* (`fields`) and *what is written back* (`writeback`), but not
*what the form shows*: no labels, input types, sections, or the form-only fields (departure and
arrival time, mileage, receiving and verifier details). `writeback.order` also already uses form
ids that aren't document fields (`transported_by` -> `client_pickup`). Decided: add one `form`
block per location config and copy it into the document, as `lab` and `assay_columns` already are.

```json
"form": {
  "sections": [
    { "id": "transport", "label": "Transportation Details", "fields": [
      { "id": "transported_by", "label": "Transported By", "type": "choice",
        "options_from": "lab.transported_by_options", "source": "client_pickup" },
      { "id": "transportation_date", "label": "Transportation Date", "type": "date",
        "source": "transportation_date" },
      { "id": "departure_time", "label": "Departure Time", "type": "time" },
      { "id": "departure_mileage", "label": "Departure Mileage", "type": "number" }
    ]},
    { "id": "receiving", "label": "Receiving Verification - LAB USE ONLY", "lab_only": true,
      "fields": [ { "id": "receiving_datetime", "label": "Receiving Date and Time", "type": "datetime" } ] }
  ],
  "sample_fields": [
    { "id": "metrc_sample_id", "label": "METRC Sample ID", "type": "text", "required_for_new": true },
    { "id": "ingestion_only", "label": "Ingestion Only", "type": "checkbox" },
    { "id": "extraction_solvent", "label": "Extraction Solvent", "type": "multi",
      "options": ["Ethanol", "Butane", "CO2", "Hydrocarbon"] }
  ]
}
```

(Illustrative; the real blocks are in `config/*.json`. MA's solvent options are
placeholders until confirmed.)

Rules:
- A field's `id` is its key in `state.fields` and in `writeback.order`; `source` is the document
  order field it is prefilled from (and compared against on send). No `source` = starts empty.
- No `writeback` entry = form-only: kept in the package and on the signed PDF, never sent
  (the push already notes these).
- `type` drives the control: `text`, `number`, `date`, `time`, `datetime`, `choice`, `multi`,
  `checkbox`, `contact`. Values are still stored as text, as the schema requires (formats: `FormField`
  in the schema). A value put back to what was downloaded counts as not edited.
- Sample columns and their order come from `form.sample_fields`, so NY's very different sample
  fields need no code.
- `readonly` fields are shown but never edited. A `contact` field sets `state.contact_id`.
- Every editable sample field must be in `writeback.sample`: `coc_push.py` refuses the package
  otherwise.

The form is read from the package's config copy (section 4), so `CocDocument` doesn't change and the
frozen Python scripts don't either. `tools/test_config.py` checks that each config's `form`,
`fields` and `writeback` agree.

### 4. Config: fetched from AWS at download, saved in the package (decided)

`coc_push.py` reads `--config` at send time, but the iPad must send offline-built packages with
exactly the config they were filled in with. So:

- **Fetched at download.** Every Download gets the location's current config from the relay along
  with the order. If the config can't be fetched, the download fails; the app never falls back to
  an older config.
- **Saved in the package.** The package carries that config (`CocPackage.config`, new, never
  changed after download). The form and Send use only this copy.

How a config change reaches iPads:

| Package | Config it uses |
|---|---|
| Downloaded after the change is published | The new one; no app update needed |
| Already on an iPad, unsent | The one it was downloaded with. To get the new one, download the order again (this starts a new, blank copy) |
| Already sent | Unchanged |

Changes are not pushed to iPads in real time: a form must not change while someone is filling it in
or after it is signed.

Details:
- Configs live in a versioned S3 bucket, published from `config/*.json` in git by a script that
  validates them first (`tools/coc_config.py publish`). Rolling back means publishing the earlier version.
- Each config has a `config_version` (shown in the app and logged on send) and a
  `min_app_version`. An app too old for the config refuses the download and asks for an update.
- Config edits cover labels, options, sections, and fields of existing types. A new field type or
  new behavior still needs an app release.

### 5. QBench credentials: AWS relay with per-device tokens (decided: gate in AWS)

The QBench client secret stays in AWS Secrets Manager and never reaches an iPad. A small AWS
relay makes the QBench calls for the app. Each iPad holds its own device token, and AWS stores
only that token's SHA-256 hash, so a lost iPad is blocked by flipping one record.

Why not have the iPad read the secret from Secrets Manager itself: the iPad would need AWS
credentials, and once it had fetched the secret, blocking the device wouldn't take it back (we'd
have to rotate the QBench secret on every device). Also, TestFlight builds are identical on every
iPad, so a per-device value can't be baked into the build; it's set when the device is enrolled.

```
iPad (device token in Keychain) ──HTTPS──► API Gateway ──► Lambda ──► QBench
                                                  │            ├─ Secrets Manager: coc/qbench/<location>
                                                  │            └─ DynamoDB coc-devices: token hash -> status
                                                  └─ CloudWatch log: device, order, call, result
```

- **Secrets Manager:** one secret per location (`coc/qbench/ma`, `coc/qbench/ny-sandbox`) with
  `QBENCH_BASE_URL`, `QBENCH_CLIENT_ID`, `QBENCH_CLIENT_SECRET`, the same values as `sandbox.env`.
- **DynamoDB `coc-devices`** (plus `coc-enrollment-codes` for unused codes)**:** key `token_hash` (SHA-256 hex of a 256-bit random token; a plain
  hash is enough because the token is random), `device_name`, `locations` allowed, `status`
  (`active` / `blocked`), `enrolled_at`, `last_seen_at`.
- **Lambda (Python):** reuses `tools/qbench_client.py`. Checks the device token's hash and status
  on every request, then forwards only an allow-list: `GET order/{id}`, `GET customers/{id}`,
  `GET customers/{id}/contacts`, `GET order/{id}/attachments`, `POST order/{id}`,
  `POST order/{id}/attachments`, `POST sample`, `POST sample/{id}`, `POST test`. Anything
  else is refused. A blocked or unknown device gets 403. The relay also serves each location's config
  itself (section 4), for the device's allowed locations only.
- **Orders are trimmed:** nested data is dropped, except each test's assay. The saved 48-sample MA
  order is 9 MB, nearly all worksheets, and a Lambda answer can't be over 6 MB.
- **Enrollment:** an admin script (`tools/coc_device.py enroll --name "MA iPad 3" --location ma`)
  creates a one-time enrollment code valid for 24 hours. It's typed into the app
  once; the app exchanges it for its device token and stores that in the Keychain as this-device-only, so it isn't copied to backups or another iPad. The relay's address is built into
  the app (`AppModel.relay`), so moving the relay needs an app update.
- **Lost iPad:** `tools/coc_device.py block --name "MA iPad 3"`. Its next request is refused. No
  secret to rotate. Packages already on the device are protected by its passcode and iPad data
  protection (and Find My can erase it); anything unsent on it is lost.
- **Fits the offline design:** the relay is only used for Download and Send. A 403 during Send
  stops the attempt like any other refusal, and the app says the iPad is blocked.
- **Later hardening:** Apple App Attest, so the relay only accepts requests from the genuine app.

In the app, `QBenchClient` becomes `RelayClient` with the same operations; the JWT sign-in is
replaced by the device token. The Python tools keep talking to QBench directly.

### 6. Choosing an order: typed in (decided)

The user picks the location and types the order. Accept either the number (`17302`) or the
display id (`VGCC17302`): leading letters are dropped to get the number QBench's v1
`GET /order/{id}` needs (MA display ids are a prefix plus the id; NY's are just the id). Before
saving, the app shows the display id, customer, sample count and date received and asks
"Is this the right order?". If a display id was typed and it doesn't match the fetched order's,
the download is refused. If the iPad already has a package for that order, the app opens it
instead of downloading a second copy (a fresh download of the same order is a separate,
deliberate action, warned about if the old one is unsent; the old copy is kept, and the newest
is the one that opens).

### 7. Getting the app onto iPads: TestFlight (pilot), then an unlisted App Store app

**TestFlight** is Apple's service for handing out test builds of an app. You upload a build from
Xcode to App Store Connect, and the people you invite install it through Apple's free TestFlight
app on their iPad. No device management is needed.
- Needs an Apple Developer Program membership as an organization ($99/year; Apple asks for a
  D-U-N-S number for the company).
- **Internal testers:** up to 100 people who are members of your App Store Connect team. Builds
  are available a few minutes after upload, with no Apple review.
- **External testers:** up to 10,000 people by email or link. The first build of each version
  goes through a short Apple beta review.
- **Each build expires after 90 days**, so someone has to upload a new build at least every three
  months. That's fine for a pilot but awkward for long-term use.

For production: an **unlisted App Store app** (decided). It's a normal App Store app that doesn't
appear in search, charts or categories; people get it only from a direct link (or through Apple
Business Manager). Apple names employee resources as a good fit. Builds don't expire, and updates
follow the usual release process.

What Apple's unlisted page says (developer.apple.com/support/unlisted-app-distribution):
- The request is only accepted once the app is **ready for final release and already submitted to
  App Review** (or already on the store). Beta or prerelease apps are declined.
- In the submission's **Review Notes**, say the app is intended for unlisted distribution, then
  send Apple's **unlisted app request form**.
- After approval, the app record's distribution method becomes "Unlisted App" (Pricing and
  Availability) for all future versions, and Apple generates the link.
- Anyone with the link can install it, so Apple suggests an in-app check against unauthorized
  use. The device enrollment in section 5 is exactly that: without an enrollment code the app
  can't reach QBench.

#### Release steps

**Now, before any code** (the account steps can take days to a couple of weeks):
1. **Apple Developer Program, organization membership.** Needs the company's legal name, a
   D-U-N-S number (look it up or request one free from Apple's D-U-N-S lookup), a company website,
   and an Account Holder with authority to sign Apple's agreements for the company. $99/year.
2. **Team roles in App Store Connect:** who uploads builds (Developer), who manages releases
   (App Manager), who are TestFlight internal testers.
3. **Pick the app's identity:** App Store name (must be unique on the store), bundle id (reverse
   domain, e.g. `com.<company-domain>.coc`), and register it as an App ID.
4. **Public web pages** the listing must link to: a privacy policy URL and a support URL.
5. **Create the app record** in App Store Connect. TestFlight builds and the final release both
   live on this one record.

**While building** (so App Review can use the app):
6. **Reviewer access.** Reviewers must be able to try it, but it only works on an enrolled iPad.
   Make enrollment codes for the NY sandbox location only, valid for the whole review period
   (`coc_device.py enroll --hours`; the default is 24). A code works only once, so make a few, each under
   its own device name ("App Review 1", "App Review 2"), for a second reviewer or a reinstall. Block those
   names afterwards. Give the reviewers a sandbox order number they can download, fill in and send.
7. **No beta wording** in the release build's UI ("test", "pilot", "beta"), or the request can be
   declined.
8. **Export compliance:** the app uses only HTTPS (standard encryption), so set
   `ITSAppUsesNonExemptEncryption` to `NO` in Info.plist and skip the yearly paperwork.
9. **App Privacy answers** ("privacy nutrition label"): the app sends customer contact details,
   sample data and signatures to our servers for app functionality, with no tracking or ads.
   The privacy policy page should say the same.

**Pilot:**
10. TestFlight internal testing on a few iPads against the NY sandbox, then PA.

**Release 1.0:**
11. Listing details: iPad screenshots (13-inch size required), description, category
    (Business), age rating questionnaire, price Free, availability (United States), copyright,
    review contact.
12. Submit 1.0 for review with Review Notes covering: intended for unlisted distribution, internal
    use only, the review enrollment codes (each works once), the sandbox order number,
    and short steps (enroll, download order, tick a column, sign, finalize, Send).
13. Right after submitting, send the **unlisted app request form**.
14. After approval, release it, then share the link with staff internally (intranet or email,
    not posted publicly). Each iPad still needs its own enrollment code to work.
15. **Updates:** bump the version, upload, submit; they stay unlisted. Each review
    needs new enrollment codes.

### 8. After Send: a PDF on the order, then the archive (decided 2026-12-24)

Signatures, mileage, times and receiving details have no QBench field, so the PDF is their only record
outside the iPad.

1. **PDF.** The iPad draws the signed COC as a PDF from the package. When all data is in QBench, Send attaches it to
   the order as its last step. If that fails, the COC is `partial` and "Send again" only has the PDF left.
   - The relay asks QBench for an upload link (v1 `attachment`, type `ORDER`) and the iPad sends the file straight
     there, so its size doesn't matter to the relay. The relay can't delete or publish attachments.
   - The file name has the order and the date and time, and is saved in the package before the first try
     (`sync.pdf`). When the answer was lost, Send looks for that name on the order, for up to about 20 seconds, so the
     PDF isn't attached twice. When the file was turned down, it is simply sent again.
   - Conflicts don't hold the PDF back: QBench keeps its value, and the PDF shows what was signed. A value that
     QBench turns down does: the COC stays `partial` without a PDF until that is solved.
   - Tried on sandbox order 35 (2026-12-24): the answer is `{"url": ...}`, without an id. The file is listed some
     seconds after the upload (10 in the test), so a 200 from the upload counts as attached, and the list is only
     looked at when that answer was lost. New attachments have `published_to_portal`, `attach_to_report` and
     `attach_to_report_email` false. `date_created` is in UTC.
   - **For internal use:** the PDF is not published to the customer. (QBench can publish an order's documents;
     staff leave that off.)
   - **Layout** (`CocPDF.swift`): rows of fields and signatures from `form.print` in the location config, then the samples
     in a table. What is filled in or signed but not in the layout is printed after it, so nothing is lost. Order
     number, customer, time of finalizing and `document_hash` are on every page. Times are the signer's own.
   - The last pages are the change history: every entry of the audit, because the iPad's copy is deleted after 90 days.
2. **Archive.** Once the data and the PDF are both in QBench, the app asks "Archive this order?". If not now, it
   can be done later from the list. An archived COC moves to an Archived list, where it can be opened (read-only),
   exported, or put back.
   - Kept as `sync.archived_at`, so the signatures and hashes don't change. Put back and archived again, the 90 days
     start over.
3. **After 90 days** in the archive the file is deleted from the iPad, but only after the relay has confirmed that
   its PDF is still on the order; without a connection it waits. A wrong clock therefore can't lose the only
   record. From then on the PDF in QBench is the record.
   - Checked each time the app comes to the front. A COC that is open on screen waits until the next time.
   - It is kept, and the Archived list says why, when the PDF or the order is gone from QBench, or when the file was
     changed after finalizing. An iPad that is no longer enrolled for the location can't check, so it keeps the COC.
4. **Downloading again.** Before downloading, the app looks on the iPad and at the order's attachments in QBench, so it
   also knows about COCs sent from another iPad. If there is one: "This order was already completed and
   submitted on <date>. Are you sure you want to download it again?"
   - In QBench it goes by the name that Send gives the PDF. The date in it is when the COC was finalized, by the
     signer's clock. A COC that is only partly sent, or was sent from a laptop with `coc_push.py`, has no PDF, so
     another iPad doesn't know about it.
   - QBench is asked together with the download, so the warning also shows the order and customer. Nothing is saved
     before the answer. If the attachments can't be read, the order isn't downloaded.
5. **Sending again from a new download** attaches another PDF beside the first and overwrites the values: the new
   download starts from what QBench has now. Still true: a value changed in QBench after that download is
   a conflict and is left alone, and tests are never removed. Signatures and the values that aren't in QBench
   start empty.

Unsigned copies that were never sent can be removed by swiping, after a confirmation. Signed or partly sent ones can't.

### 9. Signatures and hashes (decided 2026-12-24)

- **What a signature locks** is in the location config: `signed_by` on a form section or field. Without it, lab-only
  fields belong to the verifiers and everything else to the client, so a field that is added later is never
  unsigned by accident. MA: the agents sign the transportation section and the verifiers the receiving section, each without the
  other's name and number, so the second one can sign later. Arrival time and sample intake notes are nobody's. Ticks, the list of samples and the downloaded document are the client's.
- **`section_hash`** covers the values shown for the locked fields, the signer's name, the image and the time. The
  client's also covers the whole downloaded document, with the terms. Changing one of those values voids the signature
  (`signature_voided`).
- **On the iPad** signed fields have a lock. Tapping one asks first; the signature comes off when a value really changes,
  not when the question is answered. A signature can also be removed and made again.
- **`document_hash`** covers the whole package at finalization except `sync`, which Send adds to. So anything Send, the
  PDF or the archive has to remember goes in `sync`, never in `state`.
- **Finalizing** needs the location's `required_signatures`, finished samples and signatures that still match. It can't be
  undone: to correct something, download the order again. The app shows a warning on a finalized COC whose file was changed.
- **Blank fields** are named when signing (those the signer signs for) and when finalizing, as a reminder: they stop neither.
  `may_be_blank` on a form field in the location config leaves it out of the list.
- **Checking a file:** `python tools/coc_hash.py <package>` says what was changed. `coc_push.py` doesn't check.
- **What it doesn't prove:** the hashes aren't secret, so somebody who can edit the file could compute new ones. They
  show changes made by accident or by hand. Printing `document_hash` on the PDF gives a second copy to compare with.

### 10. Pennsylvania first (decided 2026-12-24)

PA is the first lab to go live. The paper form is FRM-700-PA v.08, effective 01/05/2024:

- **Sampler information:** date, time of arrival at the G/P (grower/processor), time of departure from it, time of
  arrival to the lab, and two samplers (name, signature).
- **Grower/processor information:** name, permit number, contract (Y/N), address, point of contact (name, signature),
  scale serial number, verified by, 200g +/- 1g, GPS ID, harvest sampler name, thermometer serial numbers, departure and
  lab arrival temperatures (two of each). "N/A" is written where something wasn't used.
- **Laboratory receipt:** name, signature, date and time.
- **Notes:** observations or variances from the procedure, and MJ Freeway issues.
- **Samples:** strain name, lab ID (YYYY MM DD GP #), tracking ID (original global ID), harvest lot or process lot,
  sample amount (units), comments. Tests: Full Testing, or for R&D: cannabinoids, terpenes, pesticides, heavy
  metals, residual solvents, microbials. Per sheet: product type (flower or extracted products).

The five signature roles fit: `client` is the point of contact, `agent1` and `agent2` the samplers, `verifier1` the laboratory
receipt; `verifier2` isn't used. The names shown for them are in the config (`form.signatures`).

Open:
- Which QBench fields these go to. A form field without one stays in the package and on the PDF; a sample field needs one.
- What Full Testing creates, and how it and the single columns show when a sample already has tests.
- What covers the time of arrival to the lab and the lab arrival temperatures: suggested, the laboratory receipt.

## Defined while building the app

- **Audit trail:** an entry for every edit (`AuditEntry` in the schema, `Audit.swift`). Changes to the same
  field within a minute of each other are joined into one entry.
- **Empty contact list.** Order 17302 has no customer contacts, so the contact can be "None"; the app then says that
  the order's contact won't be changed.

## Phases

Step by step, with who does what: `BUILD.md`.

1. **Contract updates** (done 2026-12-24): `form` block in both configs (NY is a placeholder),
   `LocationConfig` and `CocPackage.config` in the schema, `tools/test_config.py`.
2. **AWS relay**: Secrets Manager secrets, DynamoDB device table, config bucket and publish script,
   Lambda + API Gateway (infra as code), `tools/coc_device.py` (enroll / block / list), tests against the NY sandbox.
   *Deployed 2026-12-24 with the NY sandbox only; download, send and blocking checked (`relay/README.md`).
   Left: timing a large PA order (API Gateway allows 30 seconds).*
3. **`CocCore` Swift package** (Mac; done): models, `RelayClient`, `DocumentBuilder`,
   `Pusher`, `PackageStore`, ported tests, golden-file parity with Python.
4. **iPad app shell** (Mac; done): enrollment screen, package list with sync status, download screen
   (typed order, confirmation).
5. **Form** (done, except a trial by someone who knows the paper form): generated from `form` +
   `assay_columns`; sample grid with tick columns; new samples; contact picker; autosave after every edit.
6. **Signatures and finalize** (done): PencilKit capture, hashes, audit, lock/void rules.
7. **Send** (done): signed PDF, review (dry run), Send, result and conflicts, re-send, archive (section 8).
8. **Pilot**: NY sandbox end to end, then a live test of PA's fields
   on one order, then TestFlight internal testing on a few iPads.
9. **Later**: App Attest, production release.

## Decided (2026-12-03)

- Native Swift / SwiftUI app, iPadOS 17+ (section 1); a Mac with Xcode is available.
- Pilot via TestFlight internal testing; production as an unlisted App Store app (section 7).
- QBench secret stays in AWS Secrets Manager behind a relay; per-device tokens, hashes in AWS,
  block a lost iPad by flipping its status.
- Orders are typed in (number or display id), with a confirmation step.

Decided 2026-12-24:
- Download and Send are built in Swift; the Python scripts are retired after the pilot (section 2).
- The form is generated from the location config (section 3).
- The config is fetched from AWS at each download and saved in the package (section 4).
- Bundle id `com.greenanalyticslabs.coc`; the name under the icon is "GA Sampler".
- Pennsylvania is the first lab to use the app; MA and NY follow (section 10).
- The signed PDF is attached to the order, for internal use; sent COCs are archived for 90 days (section 8).

## Pinned from Phase 1 (for MA, after PA)

- MA QBench: create the sample fields `lab_weight_g` (number) and `lab_initials` (text), then add
  them to `config/ma.json`. Already working in the NY sandbox.
- Real extraction solvent choices, spelled as in QBench, to replace Solvent 1 to 3 in
  `config/ma.json`. Don't publish the MA config for real use before this.
- Whether departure/arrival times, mileage, receiving and verifier details should also get QBench
  fields.
- The NY form. `config/ny-sandbox.json` has PA's form for now, to try the app with.

**The look (2026-12-25):** the colors of greenanalyticslabs.com, in `Brand.swift` and the asset catalog. Dark olive
behind white text, lime for shapes (too light for text on white), the reverse in dark mode. Red and orange only mean a
problem, yellow only "lab use". `CocHeader.swift` has the header and the four steps. Form rows stay plain, because they
are filled in outdoors and in a hurry.

## Still open

- **Logo artwork (placeholders since 2026-12-25):** the app icon and the logo in the app are redrawn after the logo on
  greenanalyticslabs.com (`Logo.imageset/logo.svg`; `icon.png` is made from it, 1024 x 1024). The PDF has the website's
  own logo, 500 pixels wide (`lab.logo_data_uri` in `config/ny-sandbox.json`). Replace both with the original artwork.
  The paper form FRM-700-PA v.08 still has the old logo. MA's config has no logo for the PDF yet.
- Who can run `coc_device.py`. (The relay itself runs in `us-east-1` since 2026-12-24.)
- Does QBench let us create a narrower API client for the relay than the current one?
- App Store name and app icon, and where the privacy policy and support pages will live.
- Existing README open questions still stand (tick contents per location, NY contact field,
  contact license, form-only QBench fields, NY form, Moisture on MA).
