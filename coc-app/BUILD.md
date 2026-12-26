# COC iPad app: build steps

How to get from the first scripts to the app on staff iPads. `PLAN.md` holds the design and
the reasons; this file is the order of work. Tick steps off as you go. Paths and commands are from the `coc-app`
folder, except `shared/` and the root `private/`, which has only the QBench credentials.

## Where we are (evening of 2026-12-25)

**The app does the whole job in the NY sandbox:** enroll, download, fill in, sign, finalize, send with the PDF, archive,
export for a laptop. Stages D to H are done, except F5. H7 (Wi-Fi off during a send) and H8 (sending from a laptop) were
done by hand on the iPad. The app has the website's colors, a header with the four steps, and a placeholder icon and
logo. Everything up to commit `9fa76f8` is on GitHub, branch `coc-app`. All tests passed on that code.

**Do first:**
1. On the Mac, after the move into `coc-app` (2026-12-26): pull `coc-app`, then move what git doesn't track:
   the files in the old `private/` go to `coc-app/private/` (`relay-swift.json`, `swift-cocs`). Then run the Swift
   tests (`CLAUDE.md`): they haven't run since the move.
2. On the PC: pull `coc-app` and publish the sandbox settings again. The published ones (`20261226T042906Z`) are complete
   except for the new logo on the PDF:
   `python tools/coc_config.py publish --location ny-sandbox --bucket <ConfigBucket>`
   (the bucket: `aws cloudformation describe-stacks --stack-name coc-relay --region us-east-1 --query "Stacks[0].Outputs" --output table`)
3. On the iPad: press Run in Xcode for the new look, then download an order again. COCs that are already on the iPad
   keep the settings they were downloaded with.

**The next step is I2, `config/pa.json`.** It waits for I1:
- PA's QBench API names for the fields on the form. A sample field must have one, an order field can do without.
- Which tests each column creates, and what "Full Testing" creates.
- The open points at the end of `PLAN.md`, section 10.
- PA's API credentials go into AWS (`coc/qbench/pa`), not into a chat or a file here.

**Can be done meanwhile:** F5 (someone who knows the paper form tries the iPad), C2 and C3 (App Store record), B1 and B10
(who may enroll and block iPads), the original logo artwork as SVG or PDF, and asking whoever manages FRM-700-PA whether the
PDF may have the new logo while the paper form has the old one.

**Known limits, accepted for now:**
- A value that QBench turns down for good keeps a COC "Partly sent", without its PDF, until that is solved.
- A COC that is only partly sent, or was sent from a laptop, gives no "already submitted" warning on another iPad.
- The list doesn't show that a COC was changed after finalizing; the COC itself does.
- The website's heading font (Jost) isn't in the app. A list and a COC side by side was suggested, not decided.

**Who:** *You* = needs your accounts, a device or a decision. *Claude* = ask Claude Code to do it, then
review. Each stage ends with a check; don't start a stage that depends on it until it passes.

```
A. Save the work ─► B. Deploy relay ──────────────┐
        │                                         ▼
        └─────────► D. CocCore (Swift) ─► E. App shell ─► F. Form ─► G. Sign ─► H. Send ─► I. Pilot ─► J. Release
C. Apple account (start now, it can take weeks) ──────────────────────────────────────────┘
```

B, C and D can run at the same time.

## A. Save the work

- [x] **A1. You:** look over the uncommitted relay work, then have Claude commit it to `coc-app`.
- [x] **A2. You:** push the branch, so the Mac can get it: `git push -u origin coc-app`

**Check:** `coc-app` is on GitHub, and `private/` is not.

## B. Deploy the relay (Windows)

Only the NY sandbox is connected at this stage.

- [ ] **B1. You:** choose who may enroll and block iPads. (The AWS account and region are settled: the relay runs
  in `us-east-1` since 2026-12-24.)
- [x] **B2. You:** install the SAM CLI, then open a new terminal:
  ```powershell
  winget install Amazon.SAM-CLI
  ```
- [x] **B3. You:** sign in to AWS and check that it's the right account. `aws configure list-profiles` shows
  the profiles already on this computer.
  ```powershell
  $env:AWS_PROFILE = "<profile>"
  $env:AWS_REGION = "<region>"
  aws sts get-caller-identity
  ```
- [x] **B4. You:** set up Python for the admin tools and run the relay tests:
  ```powershell
  python -m venv ../.venv
  ../.venv/Scripts/Activate.ps1
  pip install -r relay/requirements-dev.txt
  python relay/test_relay.py
  ```
- [x] **B5. You:** deploy. Accept the defaults, and answer **y** when it says the functions have no
  authentication (the relay checks the iPad's token itself).
  ```powershell
  python relay/build.py
  sam deploy --guided --template-file relay/template.yaml --stack-name coc-relay --capabilities CAPABILITY_IAM
  ```
  Keep the three outputs: `RelayUrl`, `ConfigBucket`, `DeviceAdminPolicyArn`.
- [x] **B6. You:** in the AWS console, Secrets Manager, same region: create a secret of type "Other", named
  `coc/qbench/ny-sandbox`, with the three keys and values from `../private/sandbox.env` (without the quotes).
- [x] **B7. You:** publish the config, then enroll a test device:
  ```powershell
  python tools/coc_config.py publish --location ny-sandbox --bucket <ConfigBucket>
  python tools/coc_device.py enroll --name "Test client" --location ny-sandbox
  ```
- [x] **B8. Claude:** `relay/smoke.py`, a small test client for the deployed relay (written).
  **You:** run it with the code from B7. The last command writes a weight and initials to sample 203
  and adds a sample with one test to sandbox order 35.
  ```powershell
  python relay/smoke.py enroll --url <RelayUrl> --code <code>
  python relay/smoke.py read --order 35
  python relay/smoke.py send --order 35 --sample 203 --new-sample
  ```
- [x] **B9. You:** block the test client; the read should now fail with `403 device_blocked`.
  ```powershell
  python tools/coc_device.py block --name "Test client"
  python relay/smoke.py read --order 35
  ```
- [ ] **B10. You:** attach `DeviceAdminPolicyArn` to the people chosen in B1.

**Check:** the send worked, sending again wrote nothing, and the blocked client got a 403.

## C. Apple account (start now)

- [x] **C1. You:** Apple Developer **organization** membership: the company has one (2026-12-24).
- [ ] **C2. You:** choose the App Store name, and where the privacy policy and support pages will live.
  (Chosen 2026-12-24: bundle id `com.greenanalyticslabs.coc`; name under the icon "GA Sampler".)
- [ ] **C3. You:** register the bundle id, create the app record in App Store Connect, and add the pilot
  testers to the team.

**Check:** the app record exists. Needed for I (TestFlight), not before.

## D. `CocCore`: Download and Send in Swift (Mac)

No screens yet: a plain Swift package at `CocCore`. It needs the Mac: it uses Apple
frameworks (CryptoKit, and CoreText and others for the PDF) that Windows doesn't have.

- [x] **D1. You:** on the Mac, install Xcode from the App Store, Claude Code and Python 3; clone the repo
  and switch to `coc-app`. `private/` isn't in git and isn't needed.
- [x] **D2. Claude:** make golden files with the Python scripts from made-up orders (MA and NY): order in,
  document out; package in, planned calls out. Made by `tools/make_golden.py`; how to compare against them:
  `CocCore/Tests/CocCoreTests/Golden/README.md`.
- [x] **D3. Claude:** package skeleton and models (document, package, state, sync, config). Test: every
  golden file reads and writes back without losing anything, including fields it doesn't know.
- [x] **D4. Claude:** `DocumentBuilder`. Test: same documents as the golden files.
- [x] **D5. Claude:** `PackageStore`: one file per download, safe if the app is killed while saving.
- [x] **D6. Claude:** `RelayClient`: enroll, download, write, and the relay's error codes; refuses a config
  whose `min_app_version` is newer than the app.
- [x] **D7. Claude:** `Pusher`, with every scenario in `tools/test_coc_push.py` ported against a fake QBench.
- [x] **D8. Claude:** a command-line test program that downloads and sends a sandbox order through the relay
  (needs B): `coc-smoke`, usage at the top of `CocCore/Sources/coc-smoke/CocSmoke.swift`. Sent to
  sandbox order 35 on 2026-12-24.

**Check:** `swift test` passes; the Swift and Python dry runs plan the same calls for the same package;
one real sandbox order is sent from Swift.

## E. App shell (Mac)

- [x] **E1. Claude:** iPad app project using `CocCore`, iPadOS 17+: `CocApp/CocApp.xcodeproj`.
- [x] **E2. Claude:** enrollment screen; the device token goes in the Keychain, this device only.
- [x] **E3. Claude:** download screen: location, typed order number or display id, "Is this the right order?",
  and opening the existing copy if there is one.
- [x] **E4. Claude:** list of COCs with their send status: unsent ones first, then sent ones. Files that can't
  be read are listed too.
- [x] **E5. You:** try it on a real iPad. Done 2026-12-24 on an iPad Air, signed with the company team.

**Check:** enroll, download a sandbox order, switch on airplane mode, close and reopen the app: the order
is still there.

## F. Form (Mac)

- [x] **F1. Claude:** sections and fields drawn from the config, every field type, read-only and lab-only fields.
- [x] **F2. Claude:** contact picker, including "none" for customers with no contacts.
- [x] **F3. Claude:** sample grid with assay tick columns, sample editing, and new samples with their
  required fields.
- [x] **F4. Claude:** save after every edit, with an audit entry.
- [ ] **F5. You:** have someone who fills in the paper form do one on the iPad, and note what slows them down.

**Check:** a 48-sample order is comfortable to use; killing the app mid-edit loses nothing; the
package it saves passes `coc_push.py --dry-run`.

## G. Sign and finalize (Mac)

- [x] **G1. You decide:** which fields each signature locks. Decided 2026-12-24:

  | Signature | Locks |
  |---|---|
  | Client | client section, special instructions, samples, ticks, new samples (not lab-only fields) |
  | Agent 1, Agent 2 | transportation section, except arrival time (open, whether they sign at pickup or on arrival) and the other agent's name and number |
  | Verifier 1, Verifier 2 | receiving section, lab weight and initials, except the other verifier's name and number |
  | nobody | arrival time, sample intake notes: open until the COC is finalized |

  Changing a locked field asks first, then voids that signature. After finalizing, nothing can be changed.
- [x] **G2. Claude:** the hashing rules are in the schema (`Signature.section_hash`, `CocState.document_hash`), and who
  signs which field is in the config (`signed_by`). Built in Swift (`Seals.swift`) and in Python
  (`tools/coc_hash.py`), which must give the same hashes for the golden packages.
- [x] **G3. Claude:** signature capture with Apple Pencil or finger; locking; editing a locked field asks
  first, then voids that signature. The NY sandbox config now has PA's form. **You:** publish it
  (`python tools/coc_config.py publish --location ny-sandbox --bucket <ConfigBucket>`), then download an order again to see it.
- [x] **G4. Claude:** finalize: check the required signatures, then make the COC read-only. It also refuses what Send
  would refuse (`FinalizeProblem`), because nothing can be corrected afterwards. PA needs the point of contact, one
  sampler and the laboratory receipt (`required_signatures`). Signing and finalizing name the fields that are still
  blank; `may_be_blank` in the config says which not to name. **You:** publish the config again for that.

**Check:** the COC can't be finalized without the required signatures, and any later change to the file
is detected.

## H. Send (Mac)

- [x] **H1. Claude:** relay calls to attach a PDF to an order (`PLAN.md`, section 8), and `smoke.py attach`.
  **You:** deploy the relay. Done 2026-12-24: a made-up PDF attached to sandbox order 35 opens in QBench and
  isn't published to the customer.
- [x] **H2. Claude:** the signed COC as a PDF, in the layout of the PA form (FRM-700-PA v.08, seen 2026-12-24;
  `PLAN.md`, section 10), with "View as PDF" on a finalized COC. The layout is in the config (`form.print`).
  The MA layout (FRM-700-MA) comes with J5. **You:** publish the config again (it also has the logo and address).
- [x] **H3. Claude:** "Review before sending" (dry run), Send, progress, result, conflicts, send again; the PDF goes
  last. Tried 2026-12-25 on sandbox order 35 with the app's code: the values and the PDF arrived, and sending again
  wrote nothing. Don't send a COC that was changed after it was finalized (`wasChangedAfterFinalizing`). Keep the iPad from
  locking during a send: the COC files can't be saved while it is locked. Don't show staff the "was unticked" note
  for a column that was only partly tested and left alone: nobody unticked it.
- [x] **H4. Claude:** the archive: the question after a complete send, the Archived list, putting one back, and
  deleting after 90 days (`Archive.swift`, `ArchiveView.swift`; `PLAN.md`, section 8). Exporting an archived COC is
  H6. Swiping to delete an unsigned copy that was never sent is already done.
- [x] **H5. Claude:** "already completed and submitted" before downloading an order again, also when another iPad sent it
  (`SubmittedCOC.swift`). Tried 2026-12-25 on sandbox order 35: its PDF is recognized.
- [x] **H6. Claude:** **Export package** button (AirDrop or Files) on a finalized COC, and on a file the app can't
  read. Without it, the laptop fallback with `coc_push.py` can't get at the COC on the iPad. The laptop doesn't attach
  the PDF: sending from the iPad afterwards adds it (`README.md`).
- [x] **H7. You:** on a real iPad with a sandbox order, turn Wi-Fi off in the middle of a send, then send again. Done 2026-12-25.
- [x] **H8. You:** send one exported package from a laptop with `coc_push.py`. Done 2026-12-25.

**Check:** a sandbox order goes from download to sent on a real iPad with no help, and nothing is
duplicated in QBench after the interrupted send. Its PDF is on the order. Downloading it again warns first, and a
second send adds a second PDF.

## I. Pilot: Pennsylvania

PA is the first lab to use the app (decided 2026-12-24). Testing stays in the NY sandbox until then. Needs C, and:
- [ ] **I1. You:** PA's QBench details: the API field names for the fields on the form, which tests each column
  creates, and API credentials. **You decide** the open points in `PLAN.md`, section 10.
- [ ] **I2. Claude:** `config/pa.json`. **You:** create the secret `coc/qbench/pa` and publish the PA config.
- [ ] **I3. You:** pick one PA order that is safe to test on. **Claude:** time downloading a large PA order
  through the relay (limit 30 seconds), then send every PA field to the test order and read it back.
- [x] **I4. You:** decided 2026-12-24: the signed COC PDF comes before the pilot (stage H).
- [ ] **I5. You:** upload to TestFlight, enroll a few iPads, and run real PA orders with paper alongside.
- [ ] **I6. You:** upload a new TestFlight build before 90 days are up; builds expire.

**Check:** you've agreed how many real orders in a row must send cleanly, and reached that number.

## J. Release

- [x] **J1.** Signed COC PDF: moved to stage H.
- [ ] **J2.** App Store submission as an unlisted app: `PLAN.md`, section 7, steps 6 to 15.
- [ ] **J3.** Retire `coc_build.py`, `coc_push.py`, their tests and `make_golden.py` (the golden files stay).
  `relay/test_relay.py` uses them, so move what it needs first.
- [ ] **J4.** NY production: the real NY form, config, secret and a pilot of its own.
- [ ] **J5.** MA: create `lab_weight_g` and `lab_initials` in MA's QBench, get the real solvent choices, update
  `config/ma.json`, add the PDF layout and the secret `coc/qbench/ma`, then a test order and a pilot of its own.
