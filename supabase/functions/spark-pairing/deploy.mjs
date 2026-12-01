// functions/src/security_helpers.ts
import { Buffer } from "node:buffer";
import { createECDH, randomBytes, timingSafeEqual } from "node:crypto";
var roomIdPattern = /^[A-Z0-9]{6}$/;
var inviteSecretHashPattern = /^[a-f0-9]{64}$/;
var peerIdPattern = /^[a-f0-9]{16}$/;
var personalIdPattern = /^[A-HJ-NP-Z2-9]{10}$/;
var requestIdPattern = /^[A-Za-z0-9_-]{22}$/;
var publicKeyPattern = /^[A-Za-z0-9_-]{87}$/;
var personalIdAlphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
function isValidRoomId(roomId) {
  return typeof roomId === "string" && roomIdPattern.test(roomId);
}
function isValidPeerId(peerId) {
  return typeof peerId === "string" && peerIdPattern.test(peerId);
}
function normalizePersonalId(value) {
  if (typeof value !== "string") return null;
  const normalized = value.trim().toUpperCase().replace(/[-\s]/g, "");
  return personalIdPattern.test(normalized) ? normalized : null;
}
function isValidPersonalId(value) {
  return typeof value === "string" && personalIdPattern.test(value);
}
function isValidRequestId(value) {
  return typeof value === "string" && requestIdPattern.test(value);
}
function contactPairLockKey(firstUid, secondUid) {
  const pair = [firstUid, secondUid].sort();
  return Buffer.from(JSON.stringify(pair), "utf8").toString("base64url");
}
function generatePersonalId() {
  return Array.from(
    randomBytes(10),
    (byte) => personalIdAlphabet[byte & 31]
  ).join("");
}
function generateRoomId() {
  return Array.from(
    randomBytes(6),
    (byte) => personalIdAlphabet[byte & 31]
  ).join("");
}
function isValidKeyAgreementPublicKey(value) {
  if (typeof value !== "string" || !publicKeyPattern.test(value)) return false;
  const bytes = Buffer.from(value, "base64url");
  if (bytes.length !== 65 || bytes[0] !== 4 || bytes.toString("base64url") !== value) {
    return false;
  }
  try {
    const verifier = createECDH("prime256v1");
    verifier.generateKeys();
    verifier.computeSecret(bytes);
    return true;
  } catch {
    return false;
  }
}
function isValidInviteSecretHash(value) {
  return typeof value === "string" && inviteSecretHashPattern.test(value);
}
function inviteSecretHashMatches(candidateHash, storedHash) {
  if (!isValidInviteSecretHash(candidateHash) || !isValidInviteSecretHash(storedHash)) {
    return false;
  }
  const candidate = Buffer.from(candidateHash, "hex");
  const expected = Buffer.from(storedHash, "hex");
  return candidate.length === expected.length && timingSafeEqual(candidate, expected);
}

// supabase/functions/spark-pairing/handlers.generated.ts
function createHandlers(getDatabase2, HttpsError2) {
  const onCall = (_options, handler) => handler;
  const DATABASE_INSTANCE = "secret-calculator-fce20-default-rtdb";
  const DATABASE_REGION = "asia-southeast1";
  const MAX_ROOM_MEMBERS = 2;
  const EXPIRING_INDEX_BATCH_SIZE = 500;
  const MAX_CONTACT_REQUESTS_PER_WINDOW = 20;
  const CONTACT_REQUEST_WINDOW_MS = 24 * 60 * 60 * 1e3;
  function parseSecurePairingData(data) {
    if (typeof data !== "object" || data === null) {
      throw new HttpsError2("invalid-argument", "Invalid pairing request.");
    }
    const value = data;
    if (!isValidRoomId(value.roomId) || !isValidInviteSecretHash(value.inviteSecretHash) || !isValidPeerId(value.peerId)) {
      throw new HttpsError2("invalid-argument", "Invalid pairing credentials.");
    }
    return {
      roomId: value.roomId,
      inviteSecretHash: value.inviteSecretHash,
      peerId: value.peerId
    };
  }
  function requireAuthUid(request) {
    const uid = request.auth?.uid;
    if (!uid) throw new HttpsError2("unauthenticated", "Sign in to pair devices.");
    return uid;
  }
  function parseContactRequestInput(data) {
    if (typeof data !== "object" || data === null) {
      throw new HttpsError2("invalid-argument", "Invalid contact request.");
    }
    const value = data;
    const personalId = normalizePersonalId(value.personalId);
    if (!personalId || !isValidRequestId(value.requestId) || !isValidPeerId(value.peerId) || !isValidKeyAgreementPublicKey(value.publicKey)) {
      throw new HttpsError2("invalid-argument", "Invalid contact request details.");
    }
    return {
      personalId,
      requestId: value.requestId,
      peerId: value.peerId,
      publicKey: value.publicKey
    };
  }
  function parseContactAcceptanceInput(data) {
    if (typeof data !== "object" || data === null) {
      throw new HttpsError2("invalid-argument", "Invalid contact approval.");
    }
    const value = data;
    if (!isValidRequestId(value.requestId) || !isValidPeerId(value.peerId) || !isValidKeyAgreementPublicKey(value.publicKey)) {
      throw new HttpsError2("invalid-argument", "Invalid contact approval details.");
    }
    return {
      requestId: value.requestId,
      peerId: value.peerId,
      publicKey: value.publicKey
    };
  }
  async function ensurePersonalId(uid) {
    const database = getDatabase2();
    const userIdRef = database.ref(`users/${uid}/personalId`);
    let expectedId = (await userIdRef.get()).val();
    if (isValidPersonalId(expectedId)) {
      const mapping = await database.ref(`personalIds/${expectedId}`).transaction(
        (current) => current === null || current === uid ? uid : void 0,
        void 0,
        false
      );
      if (mapping.committed && mapping.snapshot.val() === uid) return expectedId;
    }
    for (let attempt = 0; attempt < 12; attempt += 1) {
      const candidate = generatePersonalId();
      const mappingRef = database.ref(`personalIds/${candidate}`);
      const reservation = await mappingRef.transaction(
        (current) => current === null || current === uid ? uid : void 0,
        void 0,
        false
      );
      if (!reservation.committed || reservation.snapshot.val() !== uid) continue;
      const assignment = await userIdRef.transaction(
        (current) => {
          if (current === expectedId || !isValidPersonalId(current)) return candidate;
          return current;
        },
        void 0,
        false
      );
      const assignedId = assignment.snapshot.val();
      if (assignedId === candidate) return candidate;
      await mappingRef.transaction(
        (current) => current === uid ? null : void 0,
        void 0,
        false
      );
      if (isValidPersonalId(assignedId)) {
        expectedId = assignedId;
        const assignedMapping = await database.ref(`personalIds/${assignedId}`).transaction(
          (current) => current === null || current === uid ? uid : void 0,
          void 0,
          false
        );
        if (assignedMapping.committed && assignedMapping.snapshot.val() === uid) {
          return assignedId;
        }
      } else {
        expectedId = assignedId;
      }
    }
    throw new HttpsError2(
      "resource-exhausted",
      "Could not allocate a Personal ID. Retry."
    );
  }
  async function consumeContactRequestQuota(uid) {
    const now = Date.now();
    const quotaRef = getDatabase2().ref(`internal/contactRequestLimits/${uid}`);
    const result = await quotaRef.transaction(
      (raw) => {
        const current = raw !== null && typeof raw === "object" ? raw : {};
        const start = current.windowStartedAt;
        const count = current.count;
        if (typeof start !== "number" || typeof count !== "number" || now - start >= CONTACT_REQUEST_WINDOW_MS) {
          return { windowStartedAt: now, count: 1 };
        }
        if (count >= MAX_CONTACT_REQUESTS_PER_WINDOW) return;
        return { windowStartedAt: start, count: count + 1 };
      },
      void 0,
      false
    );
    if (!result.committed) {
      throw new HttpsError2(
        "resource-exhausted",
        "Too many contact requests. Try again later."
      );
    }
  }
  async function hasContactLink(uid, otherUid) {
    const value = (await getDatabase2().ref(`users/${uid}/contacts`).get()).val();
    if (value === null || typeof value !== "object") return false;
    return Object.values(value).some(
      (raw) => raw !== null && typeof raw === "object" && raw.otherUid === otherUid
    );
  }
  const createRoomSecure = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const { roomId, inviteSecretHash, peerId } = parseSecurePairingData(request.data);
      const roomRef = getDatabase2().ref(`rooms/${roomId}`);
      const now = Date.now();
      const result = await roomRef.transaction(
        (current) => {
          if (current !== null) return;
          return {
            createdAt: now,
            createdBy: peerId,
            inviteSecretHash,
            members: {
              [uid]: { peerId, joinedAt: now }
            }
          };
        },
        void 0,
        false
      );
      if (!result.committed) {
        throw new HttpsError2("already-exists", "Choose another room code.");
      }
      return { roomId };
    }
  );
  const joinRoomSecure = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const { roomId, inviteSecretHash, peerId } = parseSecurePairingData(request.data);
      const roomRef = getDatabase2().ref(`rooms/${roomId}`);
      const now = Date.now();
      const result = await roomRef.transaction(
        (current) => {
          if (current === null || typeof current !== "object") return;
          const room = current;
          if (!inviteSecretHashMatches(inviteSecretHash, room.inviteSecretHash)) return;
          const rawMembers = room.members;
          const members = rawMembers !== null && typeof rawMembers === "object" ? rawMembers : {};
          const ownMembership = members[uid];
          if (ownMembership === void 0 && Object.keys(members).length >= MAX_ROOM_MEMBERS) {
            return;
          }
          if (ownMembership !== void 0) return room;
          return {
            ...room,
            members: {
              ...members,
              [uid]: { peerId, joinedAt: now }
            }
          };
        },
        void 0,
        false
      );
      if (!result.committed) {
        const snapshot = await roomRef.get();
        if (!snapshot.exists()) {
          throw new HttpsError2("not-found", "Secure invite not found.");
        }
        const room = snapshot.val();
        if (!inviteSecretHashMatches(inviteSecretHash, room.inviteSecretHash)) {
          throw new HttpsError2("permission-denied", "Secure invite is invalid.");
        }
        const members = room.members !== null && typeof room.members === "object" ? room.members : {};
        if (members[uid] !== void 0) return { roomId };
        if (Object.keys(members).length >= MAX_ROOM_MEMBERS) {
          throw new HttpsError2("resource-exhausted", "This room is already paired.");
        }
        throw new HttpsError2("aborted", "Pairing could not be completed. Retry.");
      }
      return { roomId };
    }
  );
  const getOrCreatePersonalId = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      return { personalId: await ensurePersonalId(uid) };
    }
  );
  const sendContactRequest = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const input = parseContactRequestInput(request.data);
      await consumeContactRequestQuota(uid);
      const database = getDatabase2();
      const senderPersonalId = await ensurePersonalId(uid);
      const ownerSnapshot = await database.ref(`personalIds/${input.personalId}`).get();
      const targetUid = ownerSnapshot.val();
      if (typeof targetUid !== "string") {
        throw new HttpsError2("not-found", "No user has that Personal ID.");
      }
      if (targetUid === uid) {
        throw new HttpsError2("invalid-argument", "You cannot add your own Personal ID.");
      }
      const registeredId = (await database.ref(`users/${targetUid}/personalId`).get()).val();
      if (registeredId !== input.personalId) {
        throw new HttpsError2("not-found", "No user has that Personal ID.");
      }
      if (await hasContactLink(uid, targetUid)) {
        throw new HttpsError2("already-exists", "You are already connected.");
      }
      const requestRef = database.ref(`users/${targetUid}/requests/${input.requestId}`);
      const priorRequest = await requestRef.get();
      if (priorRequest.exists()) {
        const prior = priorRequest.val();
        if (prior.fromUid === uid && prior.publicKey === input.publicKey) {
          return { requestId: input.requestId, alreadySent: true };
        }
        throw new HttpsError2("already-exists", "That request ID is already in use.");
      }
      const pairKey = contactPairLockKey(uid, targetUid);
      const pairLockRef = database.ref(`internal/contactPairLocks/${pairKey}`);
      const priorPairLock = (await pairLockRef.get()).val();
      try {
        const pairLock = await pairLockRef.transaction(
          (current) => current === null || current === input.requestId ? input.requestId : void 0,
          void 0,
          false
        );
        if (!pairLock.committed || pairLock.snapshot.val() !== input.requestId) {
          throw new HttpsError2(
            "already-exists",
            "A request is already waiting for this person, or they have requested you."
          );
        }
      } catch (error) {
        await pairLockRef.transaction(
          (current) => current === input.requestId ? null : void 0,
          void 0,
          false
        );
        throw error;
      }
      const pendingRef = database.ref(`pendingContactRequests/${targetUid}/${uid}`);
      let priorPendingId = null;
      try {
        if (await hasContactLink(uid, targetUid)) {
          throw new HttpsError2("already-exists", "You are already connected.");
        }
        priorPendingId = (await pendingRef.get()).val();
        const pending = await pendingRef.transaction(
          (current) => {
            if (current === null || current === input.requestId) return input.requestId;
            return;
          },
          void 0,
          false
        );
        if (!pending.committed || pending.snapshot.val() !== input.requestId) {
          throw new HttpsError2(
            "already-exists",
            "A contact request is already waiting for this person."
          );
        }
      } catch (error) {
        if (priorPairLock === null) {
          await pendingRef.transaction(
            (current) => current === input.requestId ? null : void 0,
            void 0,
            false
          );
          await pairLockRef.transaction(
            (current) => current === input.requestId ? null : void 0,
            void 0,
            false
          );
        }
        throw error;
      }
      try {
        const createdAt = Date.now();
        await database.ref().update({
          [`users/${targetUid}/requests/${input.requestId}`]: {
            requestId: input.requestId,
            fromUid: uid,
            toUid: targetUid,
            fromPersonalId: senderPersonalId,
            fromPeerId: input.peerId,
            publicKey: input.publicKey,
            status: "pending",
            createdAt
          },
          [`users/${uid}/sentRequests/${input.requestId}`]: {
            requestId: input.requestId,
            targetUid,
            targetPersonalId: input.personalId,
            status: "pending",
            createdAt
          }
        });
      } catch (error) {
        const createdRequest = await requestRef.get();
        if (!createdRequest.exists()) {
          if (priorPendingId === null) {
            await pendingRef.transaction(
              (current) => current === input.requestId ? null : void 0,
              void 0,
              false
            );
          }
          if (priorPairLock === null) {
            await pairLockRef.transaction(
              (current) => current === input.requestId ? null : void 0,
              void 0,
              false
            );
          }
        }
        throw error;
      }
      return { requestId: input.requestId, alreadySent: false };
    }
  );
  async function finishContactAcceptance(acceptorUid, requestId, acceptedRequest) {
    const requesterUid = acceptedRequest.fromUid;
    const roomId = acceptedRequest.roomId;
    const requesterPeerId = acceptedRequest.fromPeerId;
    const requesterPublicKey = acceptedRequest.publicKey;
    const acceptorPeerId = acceptedRequest.acceptedByPeerId;
    const acceptorPublicKey = acceptedRequest.acceptedByPublicKey;
    const requesterPersonalId = acceptedRequest.fromPersonalId;
    const acceptedAt = acceptedRequest.acceptedAt;
    if (typeof requesterUid !== "string" || typeof roomId !== "string" || !isValidRoomId(roomId) || !isValidPeerId(requesterPeerId) || !isValidKeyAgreementPublicKey(requesterPublicKey) || !isValidPeerId(acceptorPeerId) || !isValidKeyAgreementPublicKey(acceptorPublicKey) || !isValidPersonalId(requesterPersonalId) || typeof acceptedAt !== "number") {
      throw new HttpsError2("failed-precondition", "Contact request data is incomplete.");
    }
    const acceptorPersonalId = await ensurePersonalId(acceptorUid);
    const database = getDatabase2();
    const roomRef = database.ref(`rooms/${roomId}`);
    const roomValue = {
      createdAt: acceptedAt,
      createdBy: acceptorPeerId,
      members: {
        [requesterUid]: { peerId: requesterPeerId, joinedAt: acceptedAt },
        [acceptorUid]: { peerId: acceptorPeerId, joinedAt: acceptedAt }
      }
    };
    const roomResult = await roomRef.transaction(
      (current) => current === null ? roomValue : void 0,
      void 0,
      false
    );
    if (!roomResult.committed) {
      const existingRoom = (await roomRef.get()).val();
      const members = existingRoom?.members !== null && typeof existingRoom?.members === "object" ? existingRoom.members : {};
      const requesterMember = members[requesterUid];
      const acceptorMember = members[acceptorUid];
      const roomBelongsToThisAcceptance = existingRoom?.createdAt === acceptedAt && existingRoom?.createdBy === acceptorPeerId && requesterMember !== null && typeof requesterMember === "object" && requesterMember.peerId === requesterPeerId && acceptorMember !== null && typeof acceptorMember === "object" && acceptorMember.peerId === acceptorPeerId;
      if (!roomBelongsToThisAcceptance) {
        throw new HttpsError2("already-exists", "The generated room code is in use.");
      }
    }
    const updates = {
      [`users/${requesterUid}/contacts/${roomId}`]: {
        roomId,
        otherUid: acceptorUid,
        otherPeerId: acceptorPeerId,
        otherPublicKey: acceptorPublicKey,
        otherPersonalId: acceptorPersonalId,
        requestId,
        createdAt: acceptedAt
      },
      [`users/${acceptorUid}/contacts/${roomId}`]: {
        roomId,
        otherUid: requesterUid,
        otherPeerId: requesterPeerId,
        otherPublicKey: requesterPublicKey,
        otherPersonalId: requesterPersonalId,
        requestId,
        createdAt: acceptedAt
      },
      [`users/${requesterUid}/sentRequests/${requestId}`]: {
        requestId,
        targetUid: acceptorUid,
        targetPersonalId: acceptorPersonalId,
        status: "accepted",
        roomId,
        createdAt: acceptedAt
      },
      [`pendingContactRequests/${acceptorUid}/${requesterUid}`]: null,
      [`internal/contactPairLocks/${contactPairLockKey(requesterUid, acceptorUid)}`]: null
    };
    await database.ref().update(updates);
    return {
      roomId,
      otherUid: requesterUid,
      otherPeerId: requesterPeerId,
      otherPublicKey: requesterPublicKey,
      selfPublicKey: acceptorPublicKey,
      otherPersonalId: requesterPersonalId,
      requestId
    };
  }
  const acceptContactRequest = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const input = parseContactAcceptanceInput(request.data);
      const database = getDatabase2();
      const requestRef = database.ref(`users/${uid}/requests/${input.requestId}`);
      const snapshot = await requestRef.get();
      if (!snapshot.exists()) {
        throw new HttpsError2("not-found", "Contact request not found.");
      }
      const raw = snapshot.val();
      if (raw.toUid !== uid || typeof raw.fromUid !== "string") {
        throw new HttpsError2("permission-denied", "This request is not for your account.");
      }
      if (raw.status === "rejected") {
        throw new HttpsError2("failed-precondition", "This request was declined.");
      }
      let accepted = raw;
      if (raw.status === "pending") {
        let unusedRoomId = "";
        for (let attempt = 0; attempt < 12; attempt += 1) {
          const candidate = generateRoomId();
          if (!(await database.ref(`rooms/${candidate}`).get()).exists()) {
            unusedRoomId = candidate;
            break;
          }
        }
        if (!unusedRoomId) {
          throw new HttpsError2("resource-exhausted", "Could not allocate a private room.");
        }
        const acceptedAt = Date.now();
        const claim = await requestRef.transaction(
          (current) => {
            if (current !== null && typeof current === "object" && current.status === "pending" && current.toUid === uid) {
              return {
                ...current,
                status: "accepted",
                roomId: unusedRoomId,
                acceptedBy: uid,
                acceptedByPeerId: input.peerId,
                acceptedByPublicKey: input.publicKey,
                acceptedAt
              };
            }
            return current;
          },
          void 0,
          false
        );
        if (!claim.committed) {
          const latest = (await requestRef.get()).val();
          if (latest?.status !== "accepted" || latest.acceptedBy !== uid) {
            throw new HttpsError2("aborted", "The request changed. Refresh and retry.");
          }
          accepted = latest;
        } else {
          accepted = claim.snapshot.val();
        }
      }
      if (accepted.status !== "accepted" || accepted.acceptedBy !== uid) {
        throw new HttpsError2("failed-precondition", "This request is no longer pending.");
      }
      return finishContactAcceptance(uid, input.requestId, accepted);
    }
  );
  const rejectContactRequest = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const data = request.data;
      const requestId = data?.requestId;
      if (!isValidRequestId(requestId)) {
        throw new HttpsError2("invalid-argument", "Invalid contact request ID.");
      }
      const database = getDatabase2();
      const requestRef = database.ref(`users/${uid}/requests/${requestId}`);
      const snapshot = await requestRef.get();
      if (!snapshot.exists()) return { rejected: true };
      const current = snapshot.val();
      if (current.toUid !== uid || typeof current.fromUid !== "string") {
        throw new HttpsError2("permission-denied", "This request is not for your account.");
      }
      if (current.status === "accepted") {
        throw new HttpsError2("failed-precondition", "An accepted contact cannot be declined.");
      }
      const rejectedAt = Date.now();
      const transition = await requestRef.transaction(
        (value) => {
          if (value !== null && typeof value === "object" && value.status === "pending" && value.toUid === uid) {
            return {
              ...value,
              status: "rejected",
              rejectedAt
            };
          }
          if (value !== null && typeof value === "object" && value.status === "rejected") {
            return value;
          }
          return;
        },
        void 0,
        false
      );
      let rejected = transition.snapshot.val();
      if (!transition.committed) {
        rejected = (await requestRef.get()).val();
      }
      if (rejected?.status !== "rejected" || rejected.fromUid !== current.fromUid) {
        throw new HttpsError2("failed-precondition", "This request is no longer pending.");
      }
      await database.ref().update({
        [`users/${uid}/requests/${requestId}/rejectedAt`]: rejected.rejectedAt ?? rejectedAt,
        [`users/${current.fromUid}/sentRequests/${requestId}/status`]: "rejected",
        [`pendingContactRequests/${uid}/${current.fromUid}`]: null,
        [`internal/contactPairLocks/${contactPairLockKey(uid, current.fromUid)}`]: null
      });
      return { rejected: true };
    }
  );
  async function addAcceptedRequestClosureUpdates(updates, firstUid, secondUid, roomId, requestIdValue) {
    if (!isValidRequestId(requestIdValue)) return;
    const database = getDatabase2();
    for (const requestOwnerUid of [firstUid, secondUid]) {
      const requestSnapshot = await database.ref(`users/${requestOwnerUid}/requests/${requestIdValue}`).get();
      if (!requestSnapshot.exists()) continue;
      const contactRequest = requestSnapshot.val();
      const participantsMatch = contactRequest.fromUid === firstUid && contactRequest.toUid === secondUid || contactRequest.fromUid === secondUid && contactRequest.toUid === firstUid;
      if (contactRequest.status !== "accepted" || contactRequest.roomId !== roomId || contactRequest.toUid !== requestOwnerUid || !participantsMatch) {
        continue;
      }
      updates[`users/${requestOwnerUid}/requests/${requestIdValue}/status`] = "closed";
      updates[`users/${requestOwnerUid}/requests/${requestIdValue}/closedAt`] = Date.now();
      updates[`users/${contactRequest.fromUid}/sentRequests/${requestIdValue}/status`] = "closed";
      return;
    }
  }
  const leaveContactRoom = onCall(
    { region: DATABASE_REGION, maxInstances: 10 },
    async (request) => {
      const uid = requireAuthUid(request);
      const data = request.data;
      const roomId = data?.roomId;
      if (!isValidRoomId(roomId)) {
        throw new HttpsError2("invalid-argument", "Invalid room ID.");
      }
      const database = getDatabase2();
      const ownContactSnapshot = await database.ref(`users/${uid}/contacts/${roomId}`).get();
      const ownContactValue = ownContactSnapshot.val();
      const ownContact = ownContactValue !== null && typeof ownContactValue === "object" ? ownContactValue : {};
      const roomSnapshot = await database.ref(`rooms/${roomId}`).get();
      if (!roomSnapshot.exists()) {
        if (!ownContactSnapshot.exists()) return { removed: true };
        const updates2 = {
          [`users/${uid}/contacts/${roomId}`]: null
        };
        const linkedUid = ownContact.otherUid;
        if (typeof linkedUid === "string") {
          updates2[`users/${linkedUid}/contacts/${roomId}`] = null;
          await addAcceptedRequestClosureUpdates(
            updates2,
            uid,
            linkedUid,
            roomId,
            ownContact.requestId
          );
        }
        await database.ref().update(updates2);
        return { removed: true };
      }
      const room = roomSnapshot.val();
      const rawMembers = room.members;
      const members = rawMembers !== null && typeof rawMembers === "object" ? rawMembers : {};
      if (members[uid] === void 0) {
        if (!ownContactSnapshot.exists()) return { removed: true };
        const linkedUid = ownContact.otherUid;
        if (typeof linkedUid !== "string") {
          throw new HttpsError2("permission-denied", "You are not a member of this room.");
        }
        const updates2 = {
          [`users/${uid}/contacts/${roomId}`]: null,
          [`users/${linkedUid}/contacts/${roomId}`]: null
        };
        await addAcceptedRequestClosureUpdates(
          updates2,
          uid,
          linkedUid,
          roomId,
          ownContact.requestId
        );
        await database.ref().update(updates2);
        return { removed: true };
      }
      const otherUid = Object.keys(members).find((memberUid) => memberUid !== uid);
      const updates = {
        [`users/${uid}/contacts/${roomId}`]: null
      };
      for (const memberUid of Object.keys(members)) {
        updates[`rooms/${roomId}/members/${memberUid}`] = null;
        const member = members[memberUid];
        if (member !== null && typeof member === "object") {
          const memberPeerId = member.peerId;
          if (isValidPeerId(memberPeerId)) {
            updates[`rooms/${roomId}/tokens/${memberPeerId}`] = null;
            updates[`rooms/${roomId}/status/${memberPeerId}`] = null;
            updates[`rooms/${roomId}/profiles/${memberPeerId}`] = null;
          }
        }
      }
      if (otherUid) {
        updates[`users/${otherUid}/contacts/${roomId}`] = null;
        await addAcceptedRequestClosureUpdates(
          updates,
          uid,
          otherUid,
          roomId,
          ownContact.requestId
        );
      }
      await database.ref().update(updates);
      return { removed: true };
    }
  );
  return { createRoomSecure, joinRoomSecure, getOrCreatePersonalId, sendContactRequest, acceptContactRequest, rejectContactRequest, leaveContactRoom };
}

// supabase/functions/spark-pairing/runtime.mjs
var databaseUrl = "https://secret-calculator-fce20-default-rtdb.asia-southeast1.firebasedatabase.app";
var projectId = "secret-calculator-fce20";
var HttpsError = class extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
};
var b64 = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
var encode = (data) => b64(new TextEncoder().encode(JSON.stringify(data)));
var cachedToken;
var tokenFlight;
async function adminToken() {
  if (cachedToken && cachedToken.until > Date.now()) return cachedToken.value;
  if (tokenFlight) return tokenFlight;
  tokenFlight = (async () => {
    const account = JSON.parse(Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON") ?? "{}");
    if (account.project_id !== projectId || account.type !== "service_account") throw new HttpsError("unavailable", "Server identity is not configured.");
    const pem = account.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g, "");
    const key = await crypto.subtle.importKey("pkcs8", Uint8Array.from(atob(pem), (x) => x.charCodeAt(0)), { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
    const now = Math.floor(Date.now() / 1e3);
    const unsigned = encode({ alg: "RS256", typ: "JWT" }) + "." + encode({ iss: account.client_email, scope: "https://www.googleapis.com/auth/firebase.database https://www.googleapis.com/auth/userinfo.email", aud: "https://oauth2.googleapis.com/token", iat: now, exp: now + 3600 });
    const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned));
    const response = await fetch("https://oauth2.googleapis.com/token", { method: "POST", headers: { "Content-Type": "application/x-www-form-urlencoded" }, body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: unsigned + "." + b64(new Uint8Array(sig)) }), signal: AbortSignal.timeout(1e4) });
    if (!response.ok) throw new HttpsError("unavailable", "Server authentication unavailable.");
    const token = await response.json();
    if (typeof token.access_token !== "string") throw new HttpsError("unavailable", "Server authentication unavailable.");
    cachedToken = { value: token.access_token, until: Date.now() + Math.min(Number(token.expires_in) || 300, 3300) * 1e3 };
    return cachedToken.value;
  })();
  try {
    return await tokenFlight;
  } finally {
    tokenFlight = void 0;
  }
}
function restDatabase({ fetcher = fetch, token = adminToken } = {}) {
  const snapshot = (value) => ({ val: () => value, exists: () => value !== null && value !== void 0 });
  class Reference {
    constructor(path = "") {
      this.path = path.replace(/^\/+|\/+$/g, "");
    }
    child(path) {
      return new Reference([this.path, path].filter(Boolean).join("/"));
    }
    async request(method, value, extraHeaders = {}) {
      const encoded = this.path.split("/").map(encodeURIComponent).join("/");
      const response = await fetcher(`${databaseUrl}/${encoded}.json`, { method, headers: { Authorization: "Bearer " + await token(), "Content-Type": "application/json", ...extraHeaders }, ...value === void 0 ? {} : { body: JSON.stringify(value) }, signal: AbortSignal.timeout(1e4) });
      if (!response.ok && response.status !== 412) throw new HttpsError("unavailable", "Database operation failed.");
      return response;
    }
    async get() {
      return snapshot(await (await this.request("GET")).json());
    }
    async once(event) {
      if (event !== "value") throw new Error("Unsupported event");
      return this.get();
    }
    async set(value) {
      const r = await this.request("PUT", value);
      await r.body?.cancel();
    }
    async update(value) {
      const r = await this.request("PATCH", value);
      await r.body?.cancel();
    }
    async remove() {
      const r = await this.request("DELETE");
      await r.body?.cancel();
    }
    async transaction(update) {
      for (let attempt = 0; attempt < 12; attempt++) {
        const read = await this.request("GET", void 0, { "X-Firebase-ETag": "true" });
        const value = await read.json();
        const next = update(value);
        if (next === void 0) return { committed: false, snapshot: snapshot(value) };
        const etag = read.headers.get("etag");
        if (!etag) throw new HttpsError("unavailable", "Database transaction unavailable.");
        const write = await this.request("PUT", next, { "if-match": etag });
        if (write.status === 412) {
          await write.body?.cancel();
          continue;
        }
        return { committed: true, snapshot: snapshot(await write.json()) };
      }
      throw new HttpsError("aborted", "Concurrent update. Retry.");
    }
  }
  return { ref: (path) => new Reference(path) };
}
var getDatabase = () => restDatabase();
var jwks;
var jwksUntil = 0;
async function verifyFirebaseToken(value) {
  try {
    if (typeof value !== "string" || value.length > 8192) throw new Error();
    const parts = value.split(".");
    if (parts.length !== 3) throw new Error();
    const decode = (text) => Uint8Array.from(atob(text.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
    const header = JSON.parse(new TextDecoder().decode(decode(parts[0])));
    const claims = JSON.parse(new TextDecoder().decode(decode(parts[1])));
    const now = Math.floor(Date.now() / 1e3);
    if (header.alg !== "RS256" || typeof header.kid !== "string" || claims.aud !== projectId || claims.iss !== `https://securetoken.google.com/${projectId}` || typeof claims.sub !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(claims.sub) || !Number.isFinite(claims.exp) || claims.exp <= now || !Number.isFinite(claims.iat) || claims.iat > now + 30 || !Number.isFinite(claims.auth_time) || claims.auth_time > now + 30) throw new Error();
    if (!jwks || jwksUntil <= Date.now()) {
      const r = await fetch("https://www.googleapis.com/service_accounts/v1/jwk/securetoken@system.gserviceaccount.com", { signal: AbortSignal.timeout(1e4) });
      if (!r.ok) throw new Error();
      jwks = (await r.json()).keys;
      jwksUntil = Date.now() + 36e5;
    }
    const jwk = jwks.find((key2) => key2.kid === header.kid);
    if (!jwk) throw new Error();
    const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    if (!await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, decode(parts[2]), new TextEncoder().encode(parts[0] + "." + parts[1]))) throw new Error();
    return claims.sub;
  } catch (_) {
    throw new HttpsError("unauthenticated", "Sign in to pair devices.");
  }
}

// supabase/functions/spark-pairing/index.ts
var handlers = createHandlers(getDatabase, HttpsError);
var cors = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS", "Cache-Control": "no-store" };
var reply = (status, value) => new Response(JSON.stringify(value), { status, headers: { ...cors, "Content-Type": "application/json" } });
async function handleRequest(request) {
  if (request.method === "OPTIONS") return new Response(null, { headers: cors });
  if (request.method !== "POST") return reply(405, { error: { code: "invalid-argument", message: "POST required." } });
  try {
    const authorization = request.headers.get("authorization") ?? "";
    if (!authorization.startsWith("Bearer ")) throw new HttpsError("unauthenticated", "Sign in to pair devices.");
    const uid = await verifyFirebaseToken(authorization.slice(7));
    const reader = request.body?.getReader();
    if (!reader) throw new HttpsError("invalid-argument", "Missing request.");
    const chunks = [];
    let size = 0;
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > 8192) {
        await reader.cancel();
        throw new HttpsError("invalid-argument", "Request too large.");
      }
      chunks.push(value);
    }
    const bytes = new Uint8Array(size);
    let offset = 0;
    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.length;
    }
    let payload;
    try {
      payload = JSON.parse(new TextDecoder().decode(bytes));
    } catch (_) {
      throw new HttpsError("invalid-argument", "Invalid request.");
    }
    if (!payload || !Object.hasOwn(handlers, payload.method)) throw new HttpsError("not-found", "Unknown operation.");
    const data = await handlers[payload.method]({ auth: { uid }, data: payload.data ?? {} });
    return reply(200, { data });
  } catch (error) {
    const known = error instanceof HttpsError;
    const code = known ? error.code : "internal";
    const status = { unauthenticated: 401, "permission-denied": 403, "not-found": 404, "invalid-argument": 400, "resource-exhausted": 429, unavailable: 503 }[code] ?? 409;
    return reply(status, { error: { code, message: known ? error.message : "The operation could not be completed. Retry." } });
  }
}
export {
  HttpsError,
  createHandlers,
  handleRequest,
  restDatabase,
  verifyFirebaseToken
};
