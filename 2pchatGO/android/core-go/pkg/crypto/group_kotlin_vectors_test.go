package crypto

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"strconv"
	"strings"
	"testing"
	"unicode/utf16"
)

// testdata/group_kotlin_vectors.json was written by the Kotlin client on an
// Android emulator; its keys exist only for it. These tests rebuild every signed
// text from the frame alone, so the vectors cover each field and its order.

type kotlinFrame struct {
	Name, Wire, Canonical, Signature string
	SigningKey                       string `json:"signing_key"`
	Verified                         bool
	EventID                          string `json:"event_id"`
	AAD, Plaintext                   string
	EpochSecret                      string `json:"epoch_secret"`
	TransitionID                     string `json:"transition_id"`
}

type kotlinVectors struct {
	Quote []struct {
		UTF16  []uint16
		Quoted []uint16 `json:"quoted_utf16"`
	}
	DeviceIDs []struct {
		Fingerprint string
		DeviceID    string `json:"device_id"`
	} `json:"device_ids"`
	Events, Invites, Transitions, Control, Rosters, Unsigned []kotlinFrame
	RootAnchors                                              []struct {
		GroupID     string `json:"group_id"`
		Fingerprint string
		DeviceID    string `json:"device_id"`
		SigningKey  string `json:"signing_key"`
		Anchor      string
	} `json:"root_anchors"`
	Attachment struct {
		Manifest  string
		Size      int
		LastBlock string `json:"last_block"`
	}
	Planner struct {
		IDs      []string
		Replicas []struct {
			Key      string
			Count    int
			Selected []string
		}
		Ring []struct {
			Local      string
			Count      int
			Successors []string
		}
	}
	HLC []struct {
		Physical, Logical, Now int64
		TickPhysical           int64 `json:"tick_physical"`
		TickLogical            int64 `json:"tick_logical"`
	}
	Policy struct {
		Bits, Defaults map[string]int64
		Links          []struct {
			Text string
			Link bool
		}
	}
	Parse []struct {
		Name, Wire, Error string
		Accepted          bool
	}
}

func readKotlinVectors(t *testing.T) kotlinVectors {
	t.Helper()
	data, err := os.ReadFile("../../testdata/group_kotlin_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var v kotlinVectors
	if err := json.Unmarshal(data, &v); err != nil {
		t.Fatal(err)
	}
	if len(v.Events) != 21 || len(v.Invites) != 4 || len(v.Transitions) != 2 || len(v.Control) != 10 ||
		len(v.Rosters) != 2 || len(v.Unsigned) != 4 || len(v.Quote) != 13 || len(v.DeviceIDs) != 5 ||
		len(v.RootAnchors) != 2 || len(v.HLC) != 5 || len(v.Parse) != 16 || len(v.Planner.IDs) != 50 ||
		len(v.Planner.Replicas) != 6 || len(v.Planner.Ring) != 5 || len(v.Policy.Bits) != 17 ||
		len(v.Policy.Defaults) != 7 || len(v.Policy.Links) != 14 {
		t.Fatal("vectors are incomplete")
	}
	return v
}

// wire is a frame with numbers kept as written.
type wire map[string]any

func parseWire(t *testing.T, text string) wire {
	t.Helper()
	d := json.NewDecoder(strings.NewReader(text))
	d.UseNumber()
	var w wire
	if err := d.Decode(&w); err != nil {
		t.Fatal(err)
	}
	return w
}

func (w wire) str(key string) string {
	if w[key] == nil {
		return ""
	}
	return fmt.Sprint(w[key])
}

func (w wire) list(key string) (out []wire) {
	items, _ := w[key].([]any)
	for _, item := range items {
		m, _ := item.(map[string]any)
		out = append(out, m)
	}
	return out
}

func (w wire) strs(keys ...string) (out []string) {
	for _, key := range keys {
		out = append(out, w.str(key))
	}
	return out
}

func sha(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

// quoteUTF16 is JSONObject.quote of Android: it escapes the slash.
func quoteUTF16(in []uint16) []uint16 {
	out := []uint16{'"'}
	for _, c := range in {
		switch c {
		case '"', '\\', '/':
			out = append(out, '\\', c)
		case '\t':
			out = append(out, '\\', 't')
		case '\b':
			out = append(out, '\\', 'b')
		case '\n':
			out = append(out, '\\', 'n')
		case '\r':
			out = append(out, '\\', 'r')
		case '\f':
			out = append(out, '\\', 'f')
		default:
			if c <= 0x1f {
				for _, r := range fmt.Sprintf("\\u%04x", c) {
					out = append(out, uint16(r))
				}
				continue
			}
			out = append(out, c)
		}
	}
	return append(out, '"')
}

func quoteText(text string) string {
	return string(utf16.Decode(quoteUTF16(utf16.Encode([]rune(text)))))
}

// netstring counts UTF-16 units, as Kotlin does.
func netstring(text string) string {
	return strconv.Itoa(len(utf16.Encode([]rune(text)))) + ":" + text + "\n"
}

func checkSigned(t *testing.T, f kotlinFrame, canonical string) {
	t.Helper()
	if canonical != f.Canonical {
		t.Errorf("%s: signed text\n got %q\nwant %q", f.Name, canonical, f.Canonical)
	}
	key, err := base64.StdEncoding.Strict().DecodeString(f.SigningKey)
	if err != nil {
		t.Fatal(err)
	}
	if !f.Verified || !VerifyGroupPayload(key, canonical, f.Signature) {
		t.Errorf("%s: signature", f.Name)
	}
	if VerifyGroupPayload(key, canonical+"x", f.Signature) {
		t.Errorf("%s: signature of another text", f.Name)
	}
	if got := parseWire(t, f.Wire).str("signature"); got != f.Signature {
		t.Errorf("%s: signature in the frame", f.Name)
	}
}

func eventCanonical(w wire) string {
	expires := w.str("expires_at_ms")
	if expires == "" {
		expires = "0"
	}
	parts := append([]string{GroupSignatureDomain}, w.strs("version", "group_id", "epoch", "kind", "author_fingerprint",
		"author_device_id", "author_signing_key", "author_sequence", "previous_author_event", "control_head",
		"hlc_physical_ms", "hlc_logical", "target_event_id", "nonce", "ciphertext", "crypto_suite")...)
	return strings.Join(append(parts, expires), "\n")
}

func TestKotlinEvents(t *testing.T) {
	kinds := map[string]bool{}
	for _, f := range readKotlinVectors(t).Events {
		w := parseWire(t, f.Wire)
		checkSigned(t, f, eventCanonical(w))
		if id := sha(eventCanonical(w)); id != f.EventID || id != w.str("event_id") {
			t.Errorf("%s: event ID %s", f.Name, id)
		}
		aad := GroupAADContextV1 + strings.Join(w.strs("group_id", "epoch", "kind", "author_device_id", "author_sequence", "control_head"), "\n")
		if aad != f.AAD {
			t.Errorf("%s: AAD %q", f.Name, aad)
		}
		secret, _ := base64.StdEncoding.DecodeString(f.EpochSecret)
		want, _ := base64.StdEncoding.DecodeString(f.Plaintext)
		plain, err := GroupDecrypt(secret, []byte(aad), w.str("nonce"), w.str("ciphertext"))
		if err != nil || !bytes.Equal(plain, want) || !json.Valid(plain) {
			t.Errorf("%s: plaintext %q, %v", f.Name, plain, err)
		}
		if _, err := GroupDecrypt(secret, []byte(aad+"x"), w.str("nonce"), w.str("ciphertext")); err == nil {
			t.Errorf("%s: opened with other data", f.Name)
		}
		kinds[f.Name] = f.Name == w.str("kind")
	}
	if len(kinds) != 21 || kinds["message"] != true || kinds["ownership_transferred"] != true {
		t.Errorf("kinds %v", kinds)
	}
}

func transitionCanonical(w wire) string {
	s := "2pchat-group-owner-transition-v1\n1\n" + netstring(w.str("group_id")) + netstring(w.str("previous_owner_anchor")) +
		w.str("lineage_sequence") + "\n" + netstring(w.str("previous_control_head"))
	for _, v := range w.strs("old_owner_fingerprint", "old_owner_device_id", "old_owner_signing_key",
		"new_owner_fingerprint", "new_owner_device_id", "new_owner_signing_key") {
		s += netstring(v)
	}
	return s + w.str("created_at_ms") + "\n" + netstring(w.str("nonce"))
}

func TestKotlinOwnerLineage(t *testing.T) {
	v := readKotlinVectors(t)
	for _, f := range v.Transitions {
		canonical := transitionCanonical(parseWire(t, f.Wire))
		checkSigned(t, f, canonical)
		if id := sha("2pchat-group-owner-transition-id-v1\x00" + canonical + "\x00" + f.Signature); id != f.TransitionID {
			t.Errorf("%s: transition ID %s", f.Name, id)
		}
	}
	for _, a := range v.RootAnchors {
		if got := sha("2pchat-group-owner-root-v1\n1\n" + netstring(a.GroupID) + netstring(a.Fingerprint) + netstring(a.DeviceID) + netstring(a.SigningKey)); got != a.Anchor {
			t.Errorf("root anchor of %q: %s", a.Fingerprint, got)
		}
	}
}

func TestKotlinInvites(t *testing.T) {
	for _, f := range readKotlinVectors(t).Invites {
		w := parseWire(t, f.Wire)
		s := "2pchat-group-invite-signature-v1\n"
		for _, v := range w.strs("version", "invite_id", "group_id", "title", "description", "epoch", "epoch_secret",
			"owner_fingerprint", "sender_fingerprint", "sender_signing_key", "coordinator_fingerprint", "control_head") {
			s += v + "\n"
		}
		s += joinCursors(w["history_cursors"], "=", "\n") + "\n"
		transitions := w.list("owner_transitions")
		s += strconv.Itoa(len(transitions)) + "\n"
		for _, c := range transitions {
			s += transitionCanonical(c) + c.str("signature") + "\n"
		}
		s += strings.Join(w.strs("created_at_ms", "roster_size", "crypto_suite"), "\n") + "\n"
		members := w.list("members")
		slices.SortFunc(members, func(a, b wire) int { return strings.Compare(a.str("fingerprint"), b.str("fingerprint")) })
		for _, m := range members {
			s += strings.Join([]string{m.str("fingerprint"), strings.ReplaceAll(m.str("peer_name"), "|", ""), m.str("device_id"),
				m.str("signing_key"), m.str("role"), m.str("status")}, "|") + "\n"
		}
		for _, picture := range []string{"group_avatar", "group_wallpaper"} {
			if w[picture+"_signed"] == true {
				s += picture + "_signed=v1\n" + picture + "_data=" + w.str(picture+"_data") + "\n"
			}
		}
		checkSigned(t, f, s)
	}
}

func joinCursors(value any, pair, between string) string {
	m, _ := value.(map[string]any)
	var lines []string
	for key, n := range m {
		lines = append(lines, key+pair+fmt.Sprint(n))
	}
	slices.Sort(lines) // keys have one length
	return strings.Join(lines, between)
}

func TestKotlinControlFrames(t *testing.T) {
	for _, f := range readKotlinVectors(t).Control {
		w := parseWire(t, f.Wire)
		var parts []string
		switch w.str("type") {
		case "group_invite_response_v1":
			parts = append([]string{"2pchat-group-invite-response-v1"}, w.strs("version", "invite_id", "group_id", "accepted",
				"member_fingerprint", "member_peer_name", "member_device_id", "member_signing_key", "created_at_ms")...)
		case "group_key_package_v1":
			parts = append([]string{"2pchat-group-key-package-v1"}, w.strs("version", "group_id", "epoch", "epoch_secret",
				"recipient_device_id", "control_head", "sender_fingerprint", "sender_device_id", "sender_signing_key", "created_at_ms")...)
			for _, key := range []string{"roster_hash", "suite"} {
				if v := w.str(key); v != "" {
					parts = append(parts, key+"="+v)
				}
			}
		case "group_key_request_v1":
			var epochs []string
			items, _ := w["requested_epochs"].([]any) // sent in order
			for _, e := range items {
				epochs = append(epochs, fmt.Sprint(e))
			}
			parts = append([]string{"2pchat-group-key-request-v1"}, w.strs("version", "request_id", "group_id", "requester_device_id")...)
			parts = append(parts, strings.Join(epochs, ","), w.str("created_at_ms"))
		case "group_sync_request_v1":
			parts = append([]string{"2pchat-group-sync-request-v1"}, w.strs("version", "request_id", "group_id", "requester_device_id", "created_at_ms")...)
			parts = append(parts, joinCursors(w["cursors"], ":", ","))
		default:
			t.Fatalf("type %s", w.str("type"))
		}
		if w["supports_v2"] == true {
			parts = append(parts, "supports_v2=true")
		}
		checkSigned(t, f, strings.Join(parts, "\n"))
	}
}

func TestKotlinRosterAndQuote(t *testing.T) {
	v := readKotlinVectors(t)
	for _, q := range v.Quote {
		if got := quoteUTF16(q.UTF16); !slices.Equal(got, q.Quoted) {
			t.Errorf("quote %v: %v", q.UTF16, got)
		}
	}
	for _, f := range v.Rosters {
		w := parseWire(t, f.Wire)
		q := func(w wire, keys ...string) (s string) {
			for _, text := range w.strs(keys...) {
				s += quoteText(text) + "\n"
			}
			return s
		}
		plain := func(w wire, keys ...string) string { return strings.Join(w.strs(keys...), "\n") + "\n" }
		s := "2pchat-group-roster-snapshot-signature-v1\n1\n" + q(w, "recipient_device_id", "group_id", "control_head") +
			plain(w, "epoch", "page_index", "total_pages") + q(w, "owner_fingerprint", "owner_device_id", "owner_signing_key") +
			plain(w, "created_at_ms")
		members := w.list("members")
		s += strconv.Itoa(len(members)) + "\n"
		slices.SortFunc(members, func(a, b wire) int { return strings.Compare(a.str("device_id"), b.str("device_id")) })
		for _, m := range members {
			if m["removed_epoch"] == nil {
				m["removed_epoch"] = "-1"
			}
			s += q(m, "device_id", "fingerprint", "display_name", "peer_name", "signing_key") +
				plain(m, "role", "permissions", "status", "joined_epoch", "removed_epoch", "last_author_sequence", "created_at_ms", "updated_at_ms")
		}
		checkSigned(t, f, s)
	}
}

func TestKotlinIdentifiersAndPlans(t *testing.T) {
	v := readKotlinVectors(t)
	for _, d := range v.DeviceIDs {
		if got := sha("2pchat-group-device-v1\x00" + d.Fingerprint); got != d.DeviceID {
			t.Errorf("device ID of %s: %s", d.Fingerprint, got)
		}
	}
	for _, r := range v.Planner.Replicas {
		score := func(id string) uint64 {
			sum := sha256.Sum256([]byte(r.Key + "\x00" + id))
			return binary.BigEndian.Uint64(sum[:8])
		}
		ids := slices.Clone(v.Planner.IDs)
		slices.SortFunc(ids, func(a, b string) int {
			if x, y := score(a), score(b); x != y {
				if x > y {
					return -1
				}
				return 1
			}
			return strings.Compare(a, b)
		})
		if !slices.Equal(ids[:r.Count], r.Selected) {
			t.Errorf("replicas %d", r.Count)
		}
	}
	for _, r := range v.Planner.Ring {
		ring := slices.Clone(v.Planner.IDs[:r.Count])
		slices.Sort(ring)
		at := slices.Index(ring, r.Local)
		var got []string
		for i := 1; i <= min(3, len(ring)-1); i++ {
			got = append(got, ring[(at+i)%len(ring)])
		}
		if !slices.Equal(got, r.Successors) {
			t.Errorf("ring of %d", r.Count)
		}
	}
	for _, c := range v.HLC {
		physical, logical := c.Physical, c.Logical+1
		if c.Now > c.Physical {
			physical, logical = c.Now, 0
		} else if logical > 1_000_000 {
			physical, logical = c.Physical+1, 0
		}
		if physical != c.TickPhysical || logical != c.TickLogical {
			t.Errorf("clock %+v", c)
		}
	}
}

func TestKotlinAttachment(t *testing.T) {
	a := readKotlinVectors(t).Attachment
	m := parseWire(t, a.Manifest)
	plain := make([]byte, a.Size)
	for i := range plain {
		plain[i] = byte(i * 31 % 251)
	}
	if sum := sha256.Sum256(plain); hex.EncodeToString(sum[:]) != m.str("plaintext_sha256") {
		t.Fatal("file hash")
	}
	key, _ := base64.StdEncoding.DecodeString(m.str("content_key"))
	aes256, err := aes.NewCipher(key)
	if err != nil || len(key) != GroupAEADKeySize {
		t.Fatal("content key", err)
	}
	gcm, err := cipher.NewGCM(aes256)
	if err != nil {
		t.Fatal(err)
	}
	chunk, _ := strconv.Atoi(m.str("chunk_size"))
	blocks := m.list("blocks")
	for i, b := range blocks {
		nonce, _ := base64.StdEncoding.DecodeString(b.str("nonce"))
		part := plain[i*chunk : min((i+1)*chunk, len(plain))]
		sealed := gcm.Seal(nil, nonce, part, []byte(m.str("attachment_id")+":"+strconv.Itoa(i)))
		if sha(string(sealed)) != b.str("cid") || strconv.Itoa(len(sealed)) != b.str("ciphertext_bytes") || strconv.Itoa(len(part)) != b.str("plaintext_bytes") {
			t.Errorf("block %d", i)
		}
		if i == len(blocks)-1 && base64.StdEncoding.EncodeToString(sealed) != a.LastBlock {
			t.Error("last block")
		}
	}
	if len(blocks) != 2 {
		t.Errorf("%d blocks", len(blocks))
	}
}

// The other frames carry no signature: their fields are all there is.
func TestKotlinUnsignedFrames(t *testing.T) {
	want := map[string][]string{
		"group_store_ack_v1":          {"event_id", "group_id", "received_at_ms", "recipient_device_id"},
		"group_sync_batch_v1":         {"events", "group_id", "has_more", "request_id"},
		"group_attachment_request_v1": {"cids", "event_id", "group_id", "request_id", "requester_device_id"},
		"group_attachment_block_v1":   {"cid", "ciphertext", "group_id", "request_id", "sender_device_id"},
	}
	v := readKotlinVectors(t)
	for _, f := range v.Unsigned {
		w := parseWire(t, f.Wire)
		var keys []string
		for key := range w {
			if key != "type" && key != "version" {
				keys = append(keys, key)
			}
		}
		slices.Sort(keys)
		if !slices.Equal(keys, want[w.str("type")]) || w.str("version") != "1" {
			t.Errorf("%s: %v", f.Name, keys)
		}
		for _, e := range w.list("events") {
			if sha(eventCanonical(e)) != e.str("event_id") {
				t.Errorf("%s: event ID", f.Name)
			}
		}
	}
	accepted := map[string]bool{}
	for _, p := range v.Parse {
		accepted[p.Name] = p.Accepted
	}
	// What the Kotlin parser lets through; the new one may be stricter only where
	// no Kotlin client writes such a frame.
	for name, ok := range map[string]bool{"unchanged": true, "extra_field": true, "epoch_fraction": true, "suite_missing": true,
		"tombstone": true, "wrong_id": false, "unknown_kind": false, "version_2": false, "hlc_above": false} {
		if accepted[name] != ok {
			t.Errorf("parse %s: %v", name, accepted[name])
		}
	}
}
