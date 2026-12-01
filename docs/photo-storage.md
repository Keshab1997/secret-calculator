# Encrypted photo storage

New chat photos use the private `chat-media` bucket in Supabase project
`itjjtddqhswhlbzutocy`. Firebase Auth and Realtime Database are unchanged.
Old Firebase Storage photos retain their existing read/delete path.

The phone encrypts bytes with the existing room AES-GCM key before transport.
The gateway never receives the room secret. It validates every request against
the fixed Firebase RTDB `rooms/<room>/members` path using the caller's ID token;
the deployed Firebase rules must continue to require room membership there.
Supabase JWT gateway verification is disabled intentionally: these are Firebase
JWTs. The handler fails closed if Firebase denies access or is unavailable.
The bucket has no public/client policies; the service-role key stays in the Edge
Function environment and is never embedded in Flutter or git.

Limits: 5 MiB plaintext/photo, 30 upload attempts per room/hour. The gateway
stops accepting uploads when stored objects exceed an 800 MiB soft guardrail.
This is not a billing guarantee or an exact concurrent-upload hard cap.
Supabase free-tier storage, function invocation and egress quotas still apply.
No paid subscription or billing change was requested by this implementation.

Upload progress currently reports start/completion, not byte-level progress.
Delete-message and clear-chat use authenticated gateway deletion. Existing
Firebase scheduled expiry cleanup does NOT delete Supabase objects: expired
messages may leave encrypted objects behind. Automatic retention cleanup and
orphan cleanup remain follow-up work; do not promise physical timed deletion.
Revoked/unpaired members cannot fetch photos through the gateway, but bytes
already obtained by a participant cannot be recalled.

## Verification

- Missing bearer token returns 401; invalid Firebase token returns 403 (live).
- Flutter tests cover endpoint allowlisting, room/path validation, cross-room
  reference rejection and upload size checks. Existing encryption tests cover
  ciphertext tampering, key isolation and malformed media.
- Real paired-phone upload, second-phone read, unauthorized-room denial with a
  valid token, and cloud-object deletion still require device acceptance.
- This only replaces photo storage. Existing Firebase Cloud Functions used by
  pairing/notifications/expiry are not migrated by this change; Spark-plan
  compatibility for those services must be audited separately.

Redeploy the checked-in function with `verify_jwt = false` using Supabase CLI
or the connector. Apply the SQL migration only to a fresh deployment; it has
already been applied to the project above. The checked-in function is the same
REST-only implementation as deployed v3, with expanded formatting/comments.


## Message binding / server expiry (gateway v3)

New photo URLs include a `message` parameter, set to the pushed RTDB message
key by FirebaseService before the message write. The gateway checks the live
message at that exact path with the caller's Firebase token and matches its
stored photo room, object, endpoint and message key. Deleted or expired messages
cannot authorize a new photo download. Expiry uses gateway time and the earlier
of the stored explicit expiry and timestamp + allowed duration. An unavailable
Firebase backend or invalid timestamp fails closed. Expired-photo requests also
attempt Storage deletion; this is lazy cleanup, NOT a scheduled/offline sweep.

Unbound Supabase photo references from the pre-release v1/v2 protocol now fail
closed with 409; they are not silently granted an expiry bypass. Existing Firebase
Storage photos still follow the legacy path. If pre-release Supabase photos were
actually sent before v3, their references need migration before those photos can
be viewed again. No migration or data deletion of those objects was performed.

The server never physically deletes an object merely because an arbitrary
message key is missing or mismatched. Local regression tests execute the actual
handler with mocked Firebase/Storage responses: `node --test
supabase/tests/chat-media.test.cjs`. Those tests are NOT a successful live-pair
acceptance test. Valid-token cross-room denial is mocked, not live-verified.
