# COC relay

The iPad app reaches QBench only through this relay, so the QBench secret never leaves AWS and a
lost iPad can be blocked. Design: section 5 of `../PLAN.md`. Routes and error codes: the top
of `src/relay.py`.

| File | What it is |
|---|---|
| `src/relay.py` | The Lambda: checks the device, makes the QBench call, trims orders. |
| `src/devices.py` | Devices and one-time enrollment codes in DynamoDB. |
| `template.yaml` | Everything in AWS (SAM): API, Lambda, tables, config bucket, log, admin policy. |
| `build.py` | Collects the Lambda's files in `build/`. |
| `smoke.py` | Tries the deployed relay: enroll, download, send, send again, attach a PDF. |
| `test_relay.py` | Checks, with a simulated AWS and QBench. |
| `../tools/coc_device.py` | Enroll, block and list iPads. |
| `../tools/coc_config.py` | Check and publish location configs. |

Run the commands below from the `coc-app` folder.

## Test

```powershell
pip install -r relay/requirements-dev.txt
python relay/test_relay.py
```

## Deploy

First deployed 2026-12-24 as the stack `coc-relay` in `us-east-1`, with only the NY sandbox connected;
download, send and blocking all checked with `smoke.py`. To see its address and bucket:

```powershell
aws cloudformation describe-stacks --stack-name coc-relay --region us-east-1 --query "Stacks[0].Outputs"
```

After a change to the relay: run the tests, `python relay/build.py`, then the `sam deploy` below.

Needs the AWS SAM CLI and an AWS sign-in that may create these resources.

1. Deploy, with the region the relay should live in:
   ```powershell
   python relay/build.py
   sam deploy --guided --template-file relay/template.yaml --stack-name coc-relay --capabilities CAPABILITY_IAM
   ```
   SAM warns that the routes have no authorization. That's expected: the Lambda checks the device token.
   Note the `RelayUrl`, `ConfigBucket` and `DeviceAdminPolicyArn` it prints.
2. In Secrets Manager (same region), create the secret `coc/qbench/ny-sandbox` with the keys
   `QBENCH_BASE_URL`, `QBENCH_CLIENT_ID` and `QBENCH_CLIENT_SECRET`. The console keeps the secret out
   of the command history.
3. Publish the config: `python tools/coc_config.py publish --location ny-sandbox --bucket <ConfigBucket>`
4. Attach the device admin policy to whoever enrolls iPads.

A changed QBench secret is picked up within 10 minutes, or as soon as QBench refuses the old one.

## iPads

```powershell
python tools/coc_device.py enroll --name "MA iPad 3" --location ma
python tools/coc_device.py block --name "MA iPad 3"
python tools/coc_device.py list
```

The code works once, for 24 hours (`--hours` changes that). If the iPad loses its connection while
enrolling, the code may be used up: block the name and enroll it again.

## Limits to know about

- **30 seconds per request.** API Gateway gives up after that. A big order with finished tests is slow
  for QBench to produce (the saved 48-sample MA order is 9 MB before trimming), so time a large
  PA order before the pilot. If it's too slow, a Lambda function URL allows longer and sends the same event
  format, but has no per-route rate limits.
- **An iPad can read and write any order at its locations.** The relay limits the kinds of call, not
  which order or which fields.
