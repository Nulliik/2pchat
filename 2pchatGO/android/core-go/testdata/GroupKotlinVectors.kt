package com.example.twopchat.group

import android.content.Context
import android.os.Build
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.example.twopchat.NativeBridge
import com.example.twopchat.group.attachments.GroupAttachmentStore
import com.example.twopchat.group.crypto.EpochAeadGroupCrypto
import com.example.twopchat.group.crypto.GroupIdentitySignatures
import com.example.twopchat.group.model.DeviceId
import com.example.twopchat.group.model.GroupContentPolicy
import com.example.twopchat.group.model.GroupPermission
import com.example.twopchat.group.model.GroupRole
import com.example.twopchat.group.model.GroupRolePolicy
import com.example.twopchat.group.model.HybridLogicalClock
import com.example.twopchat.group.model.ReplicaCandidate
import com.example.twopchat.group.model.ReplicaPlanner
import com.example.twopchat.group.protocol.GroupAttachmentBlockFrame
import com.example.twopchat.group.protocol.GroupAttachmentFrames
import com.example.twopchat.group.protocol.GroupAttachmentRequest
import com.example.twopchat.group.protocol.GroupControlFrames
import com.example.twopchat.group.protocol.GroupEpochKeyPackage
import com.example.twopchat.group.protocol.GroupEventFactory
import com.example.twopchat.group.protocol.GroupEventKind
import com.example.twopchat.group.protocol.GroupInvite
import com.example.twopchat.group.protocol.GroupInviteMember
import com.example.twopchat.group.protocol.GroupInviteResponse
import com.example.twopchat.group.protocol.GroupKeyRequest
import com.example.twopchat.group.protocol.GroupOwnerLineage
import com.example.twopchat.group.protocol.GroupOwnerTransitionCertificate
import com.example.twopchat.group.protocol.GroupRosterMemberStatus
import com.example.twopchat.group.protocol.GroupRosterSnapshot
import com.example.twopchat.group.protocol.GroupRosterSnapshotMember
import com.example.twopchat.group.protocol.GroupStoreAck
import com.example.twopchat.group.protocol.GroupSyncBatch
import com.example.twopchat.group.protocol.GroupSyncRequest
import com.example.twopchat.group.protocol.GroupWireProtocol
import com.example.twopchat.group.runtime.GroupChatCoordinator
import com.example.twopchat.group.runtime.GroupRelayPlanner
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Writes group vectors of the Kotlin client. Every key here is made for them. */
@RunWith(AndroidJUnit4::class)
class G0VectorsTest {
    private val base = 1_784_000_000_000L
    private val group = "3f0c9a52-7a1e-4c8e-9a5d-0c1b2d3e4f50"
    private lateinit var key: String

    private fun b64(bytes: ByteArray) = Base64.encodeToString(bytes, Base64.NO_WRAP)
    private fun bytes(n: Int, from: Int) = ByteArray(n) { (it * 7 + from).toByte() }
    private fun fp(n: Int) = b64(bytes(32, 200 + n * 13)) // has + and /
    private fun dev(n: Int) = GroupChatCoordinator.stableDeviceId(fp(n))
    private fun sign(s: String) = GroupIdentitySignatures.sign(s)
    private fun arr(list: Iterable<Any?>) = JSONArray().apply { list.forEach { put(it) } }

    /** The frame is kept as the exact text that Kotlin sends. */
    private fun signed(name: String, frame: JSONObject, canonical: String, sig: String) = JSONObject()
        .put("name", name).put("wire", frame.toString()).put("canonical", canonical)
        .put("signing_key", key).put("signature", sig)
        .put("verified", GroupIdentitySignatures.verify(key, canonical, sig))

    private val texts = listOf(
        "plain", "a/b+c=", "quote\" back\\slash", "line\nfeed\r\ttab", "\b\u000c\u0001\u001f\u007f",
        "Привет, мир", "😀 семья 👨‍👩‍👧", "   ", "a|b|c", "</script>", "\ud800", "é", " ",
    )

    @Test
    fun write() {
        assertTrue(NativeBridge.initialize())
        key = GroupIdentitySignatures.localVerificationKey()
        val context = ApplicationProvider.getApplicationContext<Context>()
        val out = JSONObject()
        out.put("version", 1)
        out.put("source", "Kotlin client 43a4ac83 on Android API ${Build.VERSION.SDK_INT}")
        out.put("quote", arr(texts.map { JSONObject().put("utf16", arr(it.map(Char::code))).put("quoted_utf16", arr(JSONObject.quote(it).map(Char::code))) }))
        out.put("device_ids", arr((0..4).map { JSONObject().put("fingerprint", fp(it)).put("device_id", dev(it)) }))
        out.put("events", events())
        out.put("invites", invites())
        out.put("transitions", arr(listOf(transition("ascii", null, 1, fp(1)), transition("unicode", "c".repeat(64), 2, "отпечаток 😀"))))
        out.put("root_anchors", arr(listOf(fp(0), "отпечаток 😀").map {
            JSONObject().put("group_id", group).put("fingerprint", it).put("device_id", dev(0)).put("signing_key", key)
                .put("anchor", GroupOwnerLineage.rootAnchor(group, it, dev(0), key))
        }))
        out.put("control", control())
        out.put("rosters", rosters())
        out.put("unsigned", unsigned())
        out.put("attachment", attachment(context))
        out.put("planner", planner())
        out.put("hlc", hlc())
        out.put("policy", policy())
        out.put("parse", parse())
        out.put("invite_ambiguity", ambiguity())
        File(context.filesDir, "g0.json").writeText(out.toString(1), Charsets.UTF_8)
    }

    private fun events(): JSONArray {
        val factory = GroupEventFactory(EpochAeadGroupCrypto)
        val list = JSONArray()
        GroupEventKind.entries.forEachIndexed { i, kind ->
            val secret = bytes(32, i)
            val first = i == 0
            val event = factory.create(
                groupId = group, epoch = 1L + i, epochSecret = secret, kind = kind,
                authorFingerprint = fp(0), authorDeviceId = dev(0), authorSequence = 1L + i,
                previousAuthorEvent = if (first) null else "a".repeat(64),
                controlHead = if (i % 2 == 0) null else "b".repeat(64),
                hlcPhysicalMs = base + i, hlcLogical = if (i % 5 == 0) 1_000_000 else i,
                plaintextPayload = JSONObject().put("text", texts[i % texts.size]).put("n", i)
                    .put("list", JSONArray().put(1).put("я/")).put("flag", true),
                targetEventId = if (i % 3 == 0) null else "d".repeat(64),
                expiresAtMs = if (i % 4 == 0) base + 1000 else 0L,
            )
            val wire = GroupWireProtocol.eventToJson(event)
            list.put(
                signed(kind.wireName, wire, event.canonicalForSignature(), event.signatureBase64)
                    .put("event_id", event.computedEventId())
                    .put("aad", event.authenticatedData().toString(Charsets.UTF_8))
                    .put("epoch_secret", b64(secret))
                    .put("plaintext", b64(EpochAeadGroupCrypto.unprotect(
                        secret, event.authenticatedData(),
                        com.example.twopchat.group.crypto.ProtectedGroupPayload(event.nonceBase64, event.ciphertextBase64),
                    ))),
            )
        }
        return list
    }

    private fun member(n: Int, name: String, role: String, status: String, k: String) =
        GroupInviteMember(fp(n), name, dev(n), k, role, status)

    private fun invite(
        name: String, title: String, description: String, peer: String, head: String?,
        transitions: List<GroupOwnerTransitionCertificate>, picture: Boolean, flags: Boolean,
    ): JSONObject {
        val unsigned = GroupInvite(
            inviteId = "e".repeat(64), groupId = group, title = title, description = description,
            epoch = 3, epochSecretBase64 = b64(bytes(32, 5)), ownerFingerprint = fp(0),
            senderFingerprint = fp(0), senderSigningKey = key, coordinatorFingerprint = fp(0),
            controlHead = head, historyCursors = linkedMapOf(dev(1) to 0L, dev(0) to 17L),
            ownerTransitions = transitions, createdAtMs = base, rosterSize = 5,
            members = listOf(member(1, peer, "MEMBER", "INVITED", ""), member(0, "Владелец", "OWNER", "ACTIVE", key)),
            cryptoSuite = GroupWireProtocol.SUITE_V1, signatureBase64 = "",
            adminOnlyPosting = flags, torOnlyGroup = flags,
            groupAvatarDataB64 = if (picture) b64(bytes(40, 1)) else null, groupAvatarSigned = picture,
            groupWallpaperDataB64 = if (picture) b64(bytes(41, 2)) else null, groupWallpaperSigned = picture,
        )
        val canonical = unsigned.canonicalForSignature()
        val s = unsigned.copy(signatureBase64 = sign(canonical))
        GroupWireProtocol.parseInvite(JSONObject(GroupWireProtocol.inviteToJson(s).toString()))
        return signed(name, GroupWireProtocol.inviteToJson(s), canonical, s.signatureBase64)
    }

    private fun invites() = arr(listOf(
        invite("plain", "Group", "", "Bob", null, emptyList(), false, false),
        invite("unicode", "Группа 😀/\"\\", "строка\nвторая | третья", "Боб|вторая", "b".repeat(64), emptyList(), false, true),
        invite("pictures", "Group", "d", "Bob", "b".repeat(64), emptyList(), true, false),
        invite("lineage", "Group", "d", "Bob", "b".repeat(64), listOf(cert(null, 1, fp(1)), cert("c".repeat(64), 2, "отпечаток 😀")), false, false),
    ))

    private fun cert(head: String?, seq: Int, newFp: String): GroupOwnerTransitionCertificate {
        val u = GroupOwnerTransitionCertificate(
            groupId = group, previousOwnerAnchor = "f".repeat(64), lineageSequence = seq, previousControlHead = head,
            oldOwnerFingerprint = fp(0), oldOwnerDeviceId = dev(0), oldOwnerSigningKey = key,
            newOwnerFingerprint = newFp, newOwnerDeviceId = GroupChatCoordinator.stableDeviceId(newFp),
            newOwnerSigningKey = b64(bytes(32, 77)), createdAtMs = base,
            nonce = "11111111-2222-3333-4444-555555555555", signatureBase64 = "",
        )
        return u.copy(signatureBase64 = sign(u.canonicalForSignature()))
    }

    private fun transition(name: String, head: String?, seq: Int, newFp: String): JSONObject {
        val c = cert(head, seq, newFp)
        return signed(name, GroupOwnerLineage.toJson(c), c.canonicalForSignature(), c.signatureBase64)
            .put("transition_id", c.transitionId())
    }

    private fun control(): JSONArray {
        val list = JSONArray()
        for ((name, accepted, v2, peer) in listOf(
            Case("accept", true, false, "Боб 😀\nx"), Case("decline", false, false, "Bob"), Case("accept_v2", true, true, "Bob"),
        )) {
            val u = GroupInviteResponse("e".repeat(64), group, accepted, fp(1), peer, dev(1), key, base, "", v2)
            val s = u.copy(signatureBase64 = sign(u.canonicalForSignature()))
            list.put(signed("invite_response_$name", GroupControlFrames.inviteResponseToJson(s), u.canonicalForSignature(), s.signatureBase64))
        }
        for (suite in listOf(null, GroupWireProtocol.SUITE_V1)) {
            val u = GroupEpochKeyPackage(
                group, 4, b64(bytes(32, 9)), dev(1), "b".repeat(64), fp(0), dev(0), key, base, "",
                if (suite == null) null else "a".repeat(64), suite,
            )
            val s = u.copy(signatureBase64 = sign(u.canonicalForSignature()))
            list.put(signed("key_package_${suite != null}", GroupControlFrames.keyPackageToJson(s), u.canonicalForSignature(), s.signatureBase64))
        }
        for (epochs in listOf(listOf(3L), listOf(10L, 2L, 9L), emptyList())) {
            val u = GroupKeyRequest("req-1", group, dev(1), epochs, base, "")
            val s = u.copy(signatureBase64 = sign(u.canonicalForSignature()))
            list.put(signed("key_request_${epochs.size}", GroupControlFrames.keyRequestToJson(s), u.canonicalForSignature(), s.signatureBase64))
        }
        for (v2 in listOf(false, true)) {
            val u = GroupSyncRequest("req-2", group, dev(1), linkedMapOf(dev(2) to 5L, dev(0) to 0L, dev(1) to 4096L), base, v2, "")
            val s = u.copy(signatureBase64 = sign(u.canonicalForSignature()))
            list.put(signed("sync_request_$v2", GroupControlFrames.syncRequestToJson(s), u.canonicalForSignature(), s.signatureBase64))
        }
        return list
    }

    private data class Case(val name: String, val accepted: Boolean, val v2: Boolean, val peer: String)

    private fun rosters(): JSONArray {
        val names = listOf("Alice", "Боб 😀", "a/b\"c\\d", "line\nfeed\u0001", "é|x ")
        val statuses = listOf(
            GroupRole.OWNER to GroupRosterMemberStatus.ACTIVE, GroupRole.ADMINISTRATOR to GroupRosterMemberStatus.ACTIVE,
            GroupRole.MEMBER to GroupRosterMemberStatus.RESTRICTED, GroupRole.BANNED to GroupRosterMemberStatus.BANNED,
            GroupRole.LEFT to GroupRosterMemberStatus.LEFT,
        )
        val members = statuses.mapIndexed { n, (role, status) ->
            val gone = status == GroupRosterMemberStatus.BANNED || status == GroupRosterMemberStatus.LEFT
            GroupRosterSnapshotMember(
                dev(n), fp(n), names[n], names[n], if (n == 0) key else b64(bytes(32, n * 31)), role,
                if (gone) 0 else GroupRolePolicy.defaultPermissions(role).bits, status, 1, if (gone) 3L else null,
                n * 10L, base, base + n,
            )
        }
        return arr(listOf(members, members.take(1)).mapIndexed { i, page ->
            val u = GroupRosterSnapshot(dev(1), group, "b".repeat(64), 7, i, 2, fp(0), dev(0), key, base, page, "")
            val s = u.copy(signatureBase64 = sign(u.canonicalForSignature()))
            signed("page_$i", GroupControlFrames.rosterSnapshotToJson(s), u.canonicalForSignature(), s.signatureBase64)
        })
    }

    private fun unsigned(): JSONArray {
        val event = JSONObject(events().getJSONObject(0).getString("wire"))
        return arr(listOf(
            "store_ack" to GroupControlFrames.storeAckToJson(GroupStoreAck(group, "key-package:4:" + "b".repeat(64), dev(1), base)),
            "sync_batch" to GroupControlFrames.syncBatchToJson(GroupSyncBatch("req-2", group, listOf(event), true)),
            "attachment_request" to GroupAttachmentFrames.requestToJson(GroupAttachmentRequest("req-3", group, "a".repeat(64), dev(1), listOf("0".repeat(64), "f".repeat(64)))),
            "attachment_block" to GroupAttachmentFrames.blockToJson(GroupAttachmentBlockFrame("req-3", group, dev(0), "0".repeat(64), b64(bytes(33, 3)))),
        ).map { JSONObject().put("name", it.first).put("wire", it.second.toString()) })
    }

    private fun attachment(context: Context): JSONObject {
        val dir = File(context.cacheDir, "g0").apply { deleteRecursively(); mkdirs() }
        val source = File(dir, "файл.bin").apply { writeBytes(ByteArray(256 * 1024 + 100) { (it * 31 % 251).toByte() }) }
        val store = GroupAttachmentStore(File(dir, "blocks"), 256 * 1024)
        val m = store.encrypt(source, "application/octet-stream")
        // The first block is a formula, only the last one is kept.
        return JSONObject().put("manifest", m.toJson().toString()).put("size", source.length())
            .put("last_block", b64(checkNotNull(store.readBlock(m.blocks.last().ciphertextCid))))
    }

    private fun planner(): JSONObject {
        val ids = (0 until 50).map { GroupChatCoordinator.stableDeviceId("m$it") }
        return JSONObject()
            .put("ids", arr(ids))
            .put("replicas", arr(listOf(1, 3, 16).flatMap { n ->
                listOf(dev(0), dev(1)).map { k ->
                    JSONObject().put("key", k).put("count", n)
                        .put("selected", arr(ReplicaPlanner.selectReplicas(k, ids.map { ReplicaCandidate(DeviceId(it)) }, n).map { it.value }))
                }
            }))
            .put("ring", arr(listOf(1, 2, 3, 33, 50).map { n ->
                JSONObject().put("local", ids[0]).put("count", n)
                    .put("successors", arr(GroupRelayPlanner.successors(ids[0], ids.take(n))))
            }))
    }

    private fun hlc(): JSONArray {
        val list = JSONArray()
        fun one(p: Long, l: Int, now: Long) {
            val t = HybridLogicalClock(p, l, "n").tick(now)
            list.put(JSONObject().put("physical", p).put("logical", l).put("now", now).put("tick_physical", t.physicalTimeMs).put("tick_logical", t.logicalCounter))
        }
        one(10, 0, 11); one(10, 5, 10); one(10, 5, 9); one(10, 1_000_000, 10); one(10, 999_999, 3)
        return list
    }

    private fun policy(): JSONObject = JSONObject()
        .put("bits", JSONObject().apply { GroupPermission.entries.forEach { put(it.name, it.bit) } })
        .put("defaults", JSONObject().apply { GroupRole.entries.forEach { put(it.name, GroupRolePolicy.defaultPermissions(it).bits) } })
        .put("links", arr(listOf(
            "no link", "https://a.b/c", "mailto:a@b.c", "www.example.com", "example.com", "a@example.com", "файл.рф",
            "v1.2.3", "end.Next", "1.2.3.4", "ftp://x", "a.b", "пример example.org/путь", "xn--e1afmkfd.xn--p1ai",
        ).map { JSONObject().put("text", it).put("link", GroupContentPolicy.containsExternalLink(it)) }))

    /** What the Kotlin parser does with odd input. */
    private fun parse(): JSONArray {
        val good = events().getJSONObject(1).getString("wire")
        val list = JSONArray()
        fun one(name: String, change: JSONObject.() -> Unit) {
            val o = JSONObject(good).apply(change)
            val error = runCatching { GroupWireProtocol.parseEvent(JSONObject(o.toString())) }.exceptionOrNull()
            list.put(JSONObject().put("name", name).put("wire", o.toString()).put("accepted", error == null)
                .put("error", error?.message.orEmpty()))
        }
        one("unchanged") {}
        one("extra_field") { put("unknown", 1) }
        one("version_text") { put("version", "1") }
        one("version_2") { put("version", 2) }
        one("epoch_text") { put("epoch", getLong("epoch").toString()) }
        one("epoch_fraction") { put("epoch", getLong("epoch") + 0.5) }
        one("epoch_zero") { put("epoch", 0) }
        one("wrong_id") { put("event_id", "0".repeat(64)) }
        one("unknown_kind") { put("kind", "mls_commit") }
        one("group_unicode") { put("group_id", "группа") }
        one("group_space") { put("group_id", "a b") }
        one("hlc_above") { put("hlc_logical", 1_000_001) }
        one("suite_missing") { remove("crypto_suite") }
        one("expiry_negative") { put("expires_at_ms", -5) }
        one("head_empty_text") { put("control_head", "") }
        one("tombstone") { put("is_tombstoned", true); put("nonce", ""); put("ciphertext", ""); put("signature", "") }
        return list
    }

    private fun ambiguity(): JSONObject {
        fun c(title: String, description: String) = JSONObject(invite("x", title, description, "Bob", null, emptyList(), false, false).toString()).getString("canonical")
        return JSONObject().put("same", c("A\nB", "C") == c("A", "B\nC"))
    }
}
