# Spark-readiness audit — 2026-12-02

> Update: the seven pairing/identity callables have now been migrated and
> live-smoke-tested through Supabase. See `spark-pairing.md` for current scope.
> The source-audit table below records the pre-migration state. Background
> push and scheduled expiry/orphan cleanup remain outstanding.

## Verdict: NOT fully Spark-ready

This is a source audit, not a live inspection of the Firebase project's billing
or deployed Functions. No Firebase admin access was available in this session.
No billing, Firebase rules, Auth providers or existing user data were changed.

Firebase's Functions deployment guide requires Blaze for deployment:
https://firebase.google.com/docs/functions/get-started#deploy-functions-to-a-production-environment
Moving photos to Supabase does not remove the following source dependencies.

| Feature | Dependency | Consequence / next work |
|---|---|---|
| New Personal ID | `getOrCreatePersonalId` callable | Needs a replacement trusted backend before new identity allocation works without Functions. |
| Personal-ID request/accept/reject | `sendContactRequest`, `acceptContactRequest`, `rejectContactRequest` | Requires atomic identity, invite, membership and contact-directory writes. Do not replace these with permissive RTDB client rules. |
| Legacy invitation create/join | `createRoomSecure`, `joinRoomSecure` | Requires trusted transaction enforcing verifier and two-member room cap. |
| Unpair | `leaveContactRoom` | Trusted cleanup/contact updates remain backend-dependent. |
| Background push | `onNewMessage` RTDB trigger | FCM transport is distinct from this Functions-based sender; background notifications need another trusted event/sender implementation. |
| Message expiry index + scheduled deletion | `indexExpiringMessage`, `cleanupExpiredMessages` | Screen hides expired messages locally, but that is not cloud deletion. Existing server cleanup also does not delete Supabase media. |
| New photos | Private Supabase bucket + `chat-media` gateway | No Firebase Storage required for new uploads. Needs existing Firebase auth AND room membership; device acceptance outstanding. |
| Existing paired-room messages / signalling | Firebase Auth + RTDB member rules | No direct Functions call in basic message or call signalling operations. Cannot claim successful live-device operation from source inspection. |
| Existing Firebase-hosted photos | Firebase Storage fallback | No guarantee they remain accessible on Spark. Data migration not performed. |

## Changes completed in this hardening batch

- Downloaded CI #26 failing job log: analysis ran with newer stable SDK and
  produced 43 `flutter/material.dart` deprecation infos. Lints remain enabled.
- Pin Flutter 3.47.7 in `.fvmrc`; enable supported `use-fvm` on CI, manual Android
  build and release callers. Builder remains v1.19.1. Screenshot/web-preview
  workflows do not expose the same FVM input; their SDK handling is unchanged.
- Correct new upload message paths to `images/<room>/<object>.bin` so existing
  `sendMessage` validation accepts them. Physical Supabase object paths remain
  `<room>/<object>.bin`. Bind message URL and logical path to the same room/object.
- Clean up a successfully uploaded photo when chat closes or changes rooms
  before the message write. This is best effort and still requires membership.
- Do NOT delete uploaded files on ambiguous message-write errors: a timed-out
  write may have succeeded. Background orphan reconciliation is still required.

## Backend migration prerequisites

Preserve Firebase Auth/RTDB and move callable logic to Supabase Edge Functions,
with server-side Firebase token verification and least-privilege Firebase admin
credentials provisioned through a secure secret channel. Port existing atomic
transactions and security tests before switching the Flutter facade.

An alternative full Auth/database migration would be a materially larger scope:
existing identities, paired-room memberships, messages and notification tokens
would need an explicit migration/rollback design. It was NOT performed.

A scheduled media reconciler needs a trusted source for message existence and
expiry, plus private Storage deletion rights. Supabase connector access alone
provides no privileged Firebase access. Never put a service-account key in the
app/git, change Firebase rules to public, or trust an unsigned UID/room claim.

## Remaining acceptance gates

1. Secure backend credentials/integration for the callable migration.
2. Paired two-device upload/read/delete; valid-token cross-room rejection;
   revoked-member rejection; large upload rejection; retry on offline network.
3. Expiry and orphan reconciliation with offline devices, bounded batches,
   retry/idempotency and explicit retention semantics.
4. SDK-pin CI #27 succeeded for 080d942. New message-binding changes require their own CI conclusion.
5. Only then call the app Spark-ready / release-ready.


## Access boundary verified

GitHub Actions secret metadata request returned HTTP 403 (resource not accessible
by integration). This does NOT mean the repository has no secrets. No secret
values were requested, printed, exported or copied. Firebase billing/deployment
state and privileged server credentials remain unverified/unavailable.

To preserve Firebase Auth/RTDB during the migration, the owner must provision a
dedicated Firebase service account with only the required database and messaging
permissions through a secure secret channel. Store its JSON directly in the
Supabase project's Edge Function Secrets dashboard as
`FIREBASE_SERVICE_ACCOUNT_JSON`. Do not paste it into chat, upload it as an
attachment, commit it, or embed it in Flutter. The migration implementation and
transaction/security verification still remain after credential provisioning;
adding a secret alone does not migrate the application.


## Pairing migration completed

The owner provisioned the correct Firebase service account in Supabase. A
server-side credential check verified JSON/project/key, OAuth token minting and
RTDB read access without returning any credential values. Subsequent isolated
backend smoke tests also verified writes, ETag transactions and root PATCHes.
All seven mobile pairing/identity/unpair callables now point to spark-pairing;
the former credential blocker and callable-migration gate are resolved.

CI #28 succeeded for the earlier photo-binding commit 7508ce9. The current
pairing/app-switch batch requires its own CI result. No paid service was enabled.
