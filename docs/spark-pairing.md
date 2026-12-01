# Spark-compatible pairing backend

## Shipped in this batch

All seven mobile callable operations now use the fixed Supabase `spark-pairing`
endpoint, while retaining Firebase Auth, existing RTDB paths and encryption:

- getOrCreatePersonalId
- createRoomSecure / joinRoomSecure
- sendContactRequest / acceptContactRequest / rejectContactRequest
- leaveContactRoom

FirebaseFunctionsException-compatible error codes preserve existing UI handling.
No paid fallback, Firebase rules relaxation, Auth/data migration, new dependency
in pubspec, billing activation or subscription change was made.

## Runtime / trust boundary

The Edge handler verifies RS256 Firebase ID token signature against Google's
fixed securetoken JWKS, fixed audience/project and issuer, subject, expiry,
issued-at and auth-time bounds. The subject is the authenticated UID; it is never
taken from the JSON request. Only the seven named operations are exposed.

The existing functions/src/index.ts callable logic is generated into a handler
factory without rewriting the membership/key-exchange/approval rules. The REST
adapter uses Firebase ETag + if-match CAS retries for transactions and atomic
multi-location root PATCH for updates. Admin OAuth tokens are short-lived and
cached only inside the Edge runtime. The service-account JSON remains exclusively
in the Edge secret environment.

The connector supports a single source file but not sibling packaging. Therefore
loader.ts downloads the public deploy.mjs from immutable commit 69803d41a94358e377ecd88b20d53df215214599,
verifies SHA-256 c122834f444c36829006a1ce43e2a535f4e87aef0dd4fe1634ef5a4a0255be63,
and imports it as a data module once per isolate. Digest failures fail closed.
There is a GitHub raw-content availability dependency on cold starts; cached
isolates do not refetch the bundle for every request. The source contains NO
credentials. Native node:buffer and node:crypto modules are supported by Edge.

## Regeneration and deployment

From repository root:

```sh
python3 tool/generate_spark_pairing.py
npx --yes esbuild@0.25.12 supabase/functions/spark-pairing/index.ts \
  --bundle --platform=node --format=esm \
  --outfile=supabase/functions/spark-pairing/deploy.mjs
node --test supabase/tests/*.test.cjs supabase/tests/*.test.mjs
```

When changing runtime/handlers, commit the bundle, then update loader.ts to that
immutable commit and the bundle's SHA-256. Deploy loader.ts as spark-pairing with
Supabase JWT gateway verification false; Firebase JWT verification is performed
inside the actual handler. Never use mutable main/tag source or skip the digest.
Do not deploy index.ts alone through the single-file connector.

## Verification actually performed

- 8 pairing/runtime regression tests: ETag conflict retry, concurrent two-member
  room cap, wrong invite, concurrent stable Personal ID allocation, approve,
  reject, unpair, malformed ECDH keys, self requests, signed/expired/wrong-project/
  forged JWTs and missing login.
- Existing functions npm test: 7 security helper tests pass.
- Other media handler tests: 11 pass (19 total Edge tests).
- Live Edge-to-Firebase smoke used uniquely named temporary synthetic UID records
  (NOT actual Firebase Auth users). Verified Personal ID allocation, legacy room
  create/join, third-member denial, contact reject/accept and unpair.
  Cleanup succeeded; all test-created records and the temporary smoke endpoint
  were removed. Existing user data was not modified.
- Production endpoint rejects no token and malformed token with HTTP 401.
- Real phones with Google-issued Firebase tokens still need acceptance testing.

## Remaining scope (not silently claimed complete)

Background message-triggered FCM sending and scheduled expiry/orphan deletion
remain in the legacy Firebase Functions code. They have NOT been migrated by
this pairing batch. The new photo gateway blocks downloads for deleted/expired
bound messages, but that is not an offline scheduled sweep.

Supabase free-tier invocation/storage/egress and Firebase Spark quotas still
apply. Billing/subscription state has not been independently inspected by a
billing API; this implementation never enables billing or paid auto-upgrades.
An existing configured paid subscription would need owner dashboard review.
