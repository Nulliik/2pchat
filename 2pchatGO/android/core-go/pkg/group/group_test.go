package group

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"
	"unicode/utf16"

	"twopchat/core/pkg/crypto"
)

// The vectors were written by the Kotlin client; see pkg/crypto.
type vector struct {
	Name, Wire, Canonical, Signature string
	SigningKey                       string `json:"signing_key"`
	EventID                          string `json:"event_id"`
	AAD, Plaintext                   string
	EpochSecret                      string `json:"epoch_secret"`
	TransitionID                     string `json:"transition_id"`
}

type vectors struct {
	Quote []struct {
		UTF16  []uint16
		Quoted []uint16 `json:"quoted_utf16"`
	}
	DeviceIDs []struct {
		Fingerprint string
		DeviceID    string `json:"device_id"`
	} `json:"device_ids"`
	Events, Invites, Transitions, Control, Rosters, Unsigned []vector
	RootAnchors                                              []struct {
		GroupID     string `json:"group_id"`
		Fingerprint string
		DeviceID    string `json:"device_id"`
		SigningKey  string `json:"signing_key"`
		Anchor      string
	} `json:"root_anchors"`
	HLC []struct {
		Physical, Logical, Now int64
		TickPhysical           int64 `json:"tick_physical"`
		TickLogical            int64 `json:"tick_logical"`
	}
	Policy struct{ Bits, Defaults map[string]int64 }
	Parse  []struct {
		Name, Wire string
		Accepted   bool
	}
}

func loadRaw(t testing.TB) []byte {
	t.Helper()
	data, err := os.ReadFile("../../testdata/group_kotlin_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func load(t testing.TB) vectors {
	t.Helper()
	var v vectors
	if err := json.Unmarshal(loadRaw(t), &v); err != nil {
		t.Fatal(err)
	}
	if len(v.Events) != 21 || len(v.Invites) != 4 || len(v.Transitions) != 2 || len(v.Control) != 10 || len(v.Rosters) != 2 || len(v.Unsigned) != 4 {
		t.Fatal("vectors")
	}
	return v
}

// decode reads a frame as the session does, and strictly; both must agree.
func decode(t testing.TB, wire string) Fields {
	t.Helper()
	var loose Fields
	if err := json.Unmarshal([]byte(wire), &loose); err != nil {
		t.Fatal(err)
	}
	strict, err := Decode([]byte(wire))
	if err != nil {
		t.Fatal(err)
	}
	a, errA := Parse(loose)
	b, errB := Parse(strict)
	if !errors.Is(errA, errB) || !reflect.DeepEqual(a, b) {
		t.Fatalf("%v %v\n%+v\n%+v", errA, errB, a, b)
	}
	return loose
}

type signed interface {
	Frame
	canonical() string
	Verify(ed25519.PublicKey) error
}

// parseSigned reads a signed frame. A transition has no type.
func parseSigned(f Fields) (signed, error) {
	if f["type"] == nil {
		return asSigned(ParseTransition(f))
	}
	frame, err := Parse(f)
	if err != nil {
		return nil, err
	}
	s, ok := frame.(signed)
	if !ok {
		return nil, ErrUnsupported
	}
	return s, nil
}

func asSigned[T signed](s T, err error) (signed, error) {
	if err != nil {
		return nil, err
	}
	return s, nil
}

func key(t testing.TB, text string) ed25519.PublicKey {
	t.Helper()
	b, ok := unbase64(text)
	if !ok || len(b) != 32 {
		t.Fatal("key")
	}
	return b
}

func TestFramesOfKotlin(t *testing.T) {
	v := load(t)
	refused := []string{}
	for _, f := range slices.Concat(v.Events, v.Invites, v.Transitions, v.Control, v.Rosters) {
		var fields Fields
		if err := json.Unmarshal([]byte(f.Wire), &fields); err != nil {
			t.Fatal(err)
		}
		s, err := parseSigned(fields)
		if err != nil {
			refused = append(refused, f.Name)
			continue
		}
		if s.canonical() != f.Canonical {
			t.Errorf("%s: signed text\n got %q\nwant %q", f.Name, s.canonical(), f.Canonical)
		}
		if err := s.Verify(key(t, f.SigningKey)); err != nil {
			t.Errorf("%s: %v", f.Name, err)
		}
		other, _, _ := ed25519.GenerateKey(nil)
		if s.Verify(other) == nil || s.Verify(nil) == nil || s.Verify(other[:31]) == nil {
			t.Errorf("%s: another key", f.Name)
		}
		// Written again it is the same frame.
		raw, err := json.Marshal(s.Fields())
		if err != nil {
			t.Fatal(err)
		}
		again, err := Decode(raw)
		if err != nil {
			t.Fatal(err)
		}
		if same, err := parseSigned(again); err != nil || !reflect.DeepEqual(same, s) {
			t.Errorf("%s: written again %v", f.Name, err)
		}
		for name, value := range fields {
			if wrote, ok := again[name]; !ok && value != nil || ok && fmt.Sprint(wrote) != fmt.Sprint(normal(value)) {
				t.Errorf("%s: %s is %v, was %v", f.Name, name, wrote, value)
			}
		}
	}
	// Fingerprints that are no keys, and a request for nothing: no Kotlin client
	// makes them.
	if !slices.Equal(refused, []string{"lineage", "unicode", "key_request_0"}) {
		t.Errorf("refused %v", refused)
	}
	for _, f := range v.Unsigned {
		fields := decode(t, f.Wire)
		frame, err := Parse(fields)
		// The block of the vector does not match its name.
		if f.Name == "attachment_block" {
			if err == nil {
				t.Error("a block under another name")
			}
			continue
		}
		if err != nil {
			t.Errorf("%s: %v", f.Name, err)
			continue
		}
		raw, _ := json.Marshal(frame.Fields())
		again, err := Decode(raw)
		if err != nil {
			t.Fatal(err)
		}
		if same, err := Parse(again); err != nil || !reflect.DeepEqual(same, frame) {
			t.Errorf("%s: written again %v", f.Name, err)
		}
	}
}

// normal prints numbers as json.Number does.
func normal(value any) any {
	raw, _ := json.Marshal(value)
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	var out any
	_ = d.Decode(&out)
	return out
}

func TestEventsOfKotlin(t *testing.T) {
	for _, f := range load(t).Events {
		e, err := ParseEvent(decode(t, f.Wire))
		if err != nil {
			t.Fatal(f.Name, err)
		}
		if e.ID != f.EventID || string(e.aad()) != f.AAD || string(e.Kind) != f.Name {
			t.Errorf("%s: %s %q", f.Name, e.ID, e.aad())
		}
		secret, _ := base64.StdEncoding.DecodeString(f.EpochSecret)
		content, err := e.Open(secret)
		if err != nil {
			t.Fatal(f.Name, err)
		}
		plain, _ := base64.StdEncoding.DecodeString(f.Plaintext)
		want, err := Decode(plain)
		if err != nil || !reflect.DeepEqual(content, want) {
			t.Errorf("%s: %v, %v", f.Name, content, err)
		}
		secret[0] ^= 1
		if _, err := e.Open(secret); err == nil {
			t.Errorf("%s: another secret", f.Name)
		}
		for what, change := range map[string]func(*Event){
			"group": func(e *Event) { e.GroupID += "x" }, "epoch": func(e *Event) { e.Epoch++ }, "kind": func(e *Event) { e.Kind += "x" },
			"device": func(e *Event) { e.Device = strings.Repeat("1", 64) }, "sequence": func(e *Event) { e.Sequence++ }, "head": func(e *Event) { e.Head = strings.Repeat("2", 64) },
		} {
			secret, _ := base64.StdEncoding.DecodeString(f.EpochSecret)
			changed := e
			change(&changed)
			if _, err := changed.Open(secret); err == nil {
				t.Errorf("%s: opened with another %s", f.Name, what)
			}
		}
	}
}

func TestIdentifiersOfKotlin(t *testing.T) {
	v := load(t)
	for _, q := range v.Quote {
		// Go texts hold no lone surrogate.
		if len(q.UTF16) == 1 && utf16.IsSurrogate(rune(q.UTF16[0])) {
			continue
		}
		if got := quote(string(utf16.Decode(q.UTF16))); !slices.Equal(utf16.Encode([]rune(got)), q.Quoted) {
			t.Errorf("quote %v: %s", q.UTF16, got)
		}
	}
	for _, d := range v.DeviceIDs {
		if DeviceID(d.Fingerprint) != d.DeviceID {
			t.Error(d.Fingerprint)
		}
	}
	for _, a := range v.RootAnchors {
		if got := RootAnchor(a.GroupID, a.Fingerprint, a.SigningKey); a.DeviceID == DeviceID(a.Fingerprint) && got != a.Anchor {
			t.Errorf("anchor %s", got)
		}
	}
	// Lengths are UTF-16 units: the fingerprint of this vector is no key, so only
	// its signed text is compared.
	for _, f := range v.Transitions {
		var w map[string]any
		_ = json.Unmarshal([]byte(f.Wire), &w)
		s := func(k string) string { text, _ := w[k].(string); return text }
		c := Transition{GroupID: s("group_id"), PreviousAnchor: s("previous_owner_anchor"), Sequence: int64(w["lineage_sequence"].(float64)),
			PreviousHead: s("previous_control_head"), OldFingerprint: s("old_owner_fingerprint"), OldDevice: s("old_owner_device_id"),
			OldKey: s("old_owner_signing_key"), NewFingerprint: s("new_owner_fingerprint"), NewDevice: s("new_owner_device_id"),
			NewKey: s("new_owner_signing_key"), Created: int64(w["created_at_ms"].(float64)), Nonce: s("nonce"), Signature: s("signature")}
		if c.canonical() != f.Canonical || c.ID() != f.TransitionID {
			t.Errorf("%s: %q", f.Name, c.canonical())
		}
	}
	for _, c := range v.HLC {
		if got := (Clock{c.Physical, c.Logical}).Tick(c.Now); got != (Clock{c.TickPhysical, c.TickLogical}) {
			t.Errorf("clock %+v: %+v", c, got)
		}
	}
	for role, bits := range v.Policy.Defaults {
		if int64(DefaultPermissions(Role(role))) != bits {
			t.Errorf("%s: %d", role, DefaultPermissions(Role(role)))
		}
	}
	for name, p := range map[string]Permission{
		"POST_MESSAGES": PostMessages, "POST_MEDIA": PostMedia, "ADD_REACTIONS": AddReactions, "EDIT_OWN_MESSAGES": EditOwn, "DELETE_OWN_MESSAGES": DeleteOwn,
		"EDIT_ANY_MESSAGES": EditAny, "DELETE_ANY_MESSAGES": DeleteAny, "PIN_MESSAGES": PinMessages, "MANAGE_GROUP_INFO": ManageInfo,
		"INVITE_MEMBERS": InviteMembers, "REMOVE_MEMBERS": RemoveMembers, "RESTRICT_MEMBERS": RestrictMembers, "BAN_MEMBERS": BanMembers,
		"ASSIGN_ROLES": AssignRoles, "MANAGE_INVITE_LINKS": ManageLinks, "VIEW_ADMIN_LOG": ViewLog, "POST_LINKS": PostLinks,
	} {
		if v.Policy.Bits[name] != int64(p) {
			t.Error(name)
		}
	}
}

// Where the parser differs from that of Kotlin.
func TestParserAndKotlin(t *testing.T) {
	stricter := map[string]bool{"epoch_text": true, "epoch_fraction": true, "version_text": true, "expiry_negative": true}
	for _, p := range load(t).Parse {
		var f Fields
		if err := json.Unmarshal([]byte(p.Wire), &f); err != nil {
			t.Fatal(err)
		}
		_, err := ParseEvent(f)
		if want := p.Accepted && !stricter[p.Name]; (err == nil) != want {
			t.Errorf("%s: %v, Kotlin accepts %v", p.Name, err, p.Accepted)
		}
	}
}

type testKeys struct {
	Signer
	fingerprint string
}

func newKeys(t testing.TB, n byte) testKeys {
	t.Helper()
	seed := bytes.Repeat([]byte{n}, 32)
	id, err := crypto.IdentityKeyPairFromSeed(seed)
	if err != nil {
		t.Fatal(err)
	}
	return testKeys{Signer{id.Signing}, id.Fingerprint()}
}

func (k testKeys) pub() ed25519.PublicKey { return k.Key.Public().(ed25519.PublicKey) }

// samples are one frame of each signed type, made here.
func samples(t testing.TB) map[string]signed {
	t.Helper()
	owner, other := newKeys(t, 1), newKeys(t, 2)
	h := func(c string) string { return strings.Repeat(c, 64) }
	secret := bytes.Repeat([]byte{7}, 32)
	out := map[string]signed{}
	add := func(name string, s signed, err error) {
		if err != nil {
			t.Fatal(name, err)
		}
		out[name] = s
	}
	event, err := Event{GroupID: "g", Epoch: 2, Kind: Reply, Fingerprint: owner.fingerprint, Sequence: 3, Previous: h("a"), Head: h("b"),
		Clock: Clock{1000, 5}, Target: h("c"), Expires: 5000}.Seal(owner.Signer, secret, []byte(`{"text":"привет"}`))
	add("event", event, err)
	transition, err := Transition{GroupID: "g", PreviousAnchor: h("a"), Sequence: 1, PreviousHead: h("b"), OldFingerprint: owner.fingerprint,
		OldDevice: DeviceID(owner.fingerprint), NewFingerprint: other.fingerprint, NewDevice: DeviceID(other.fingerprint), NewKey: other.Public(),
		Created: 1000, Nonce: "n"}.Sign(owner.Signer)
	add("transition", transition, err)
	invite, err := Invite{ID: h("e"), GroupID: "g", Title: "Группа", About: "a\nb", Epoch: 2, Secret: base64.StdEncoding.EncodeToString(secret),
		Head: h("b"), Cursors: map[string]int64{h("1"): 4, h("2"): 0}, Transitions: []Transition{transition}, Created: 1000, RosterSize: 3,
		Owner:     InviteMember{owner.fingerprint, DeviceID(owner.fingerprint), "Owner", ""},
		Recipient: InviteMember{other.fingerprint, DeviceID(other.fingerprint), "Other", ""},
		Avatar:    base64.StdEncoding.EncodeToString([]byte("picture")), Wallpaper: base64.StdEncoding.EncodeToString([]byte("wall")), TorOnly: true}.Sign(owner.Signer)
	add("invite", invite, err)
	response, err := InviteResponse{InviteID: h("e"), GroupID: "g", Accepted: true, Fingerprint: other.fingerprint, Name: "Other", Created: 1000}.Sign(other.Signer)
	add("response", response, err)
	pkg, err := KeyPackage{GroupID: "g", Epoch: 3, Secret: base64.StdEncoding.EncodeToString(secret), Recipient: DeviceID(other.fingerprint),
		Head: h("b"), Fingerprint: owner.fingerprint, Created: 1000, Suite: Suite}.Sign(owner.Signer)
	add("package", pkg, err)
	request, err := KeyRequest{ID: "r", GroupID: "g", Device: DeviceID(other.fingerprint), Epochs: []int64{9, 2}, Created: 1000}.Sign(other.Signer)
	add("request", request, err)
	row := func(k testKeys, role Role, status Status, removed int64) RosterMember {
		m := RosterMember{Device: DeviceID(k.fingerprint), Fingerprint: k.fingerprint, Name: "n/\"", Peer: "p", SigningKey: k.Public(), Role: role,
			Permissions: DefaultPermissions(role), Status: status, Joined: 1, Removed: removed, Sequence: 4, Created: 1, Updated: 2}
		return m
	}
	page, err := RosterPage{Recipient: DeviceID(other.fingerprint), GroupID: "g", Head: h("b"), Epoch: 4, Pages: 1, Fingerprint: owner.fingerprint,
		Created: 1000, Members: []RosterMember{row(owner, Owner, Active, 0), row(other, Member, Active, 0), row(newKeys(t, 3), leftRole, Left, 2)}}.Sign(owner.Signer)
	add("roster", page, err)
	sync, err := SyncRequest{ID: "r", GroupID: "g", Device: DeviceID(other.fingerprint), Cursors: map[string]int64{h("1"): 4, h("2"): 0}, Created: 1000}.Sign(other.Signer)
	add("sync", sync, err)
	return out
}

func sampleKey(t testing.TB, name string) ed25519.PublicKey {
	if name == "response" || name == "request" || name == "sync" {
		return newKeys(t, 2).pub()
	}
	return newKeys(t, 1).pub()
}

func TestSignedFramesMadeHere(t *testing.T) {
	for name, s := range samples(t) {
		if err := s.Verify(sampleKey(t, name)); err != nil {
			t.Errorf("%s: %v", name, err)
		}
		if size := Size(s.Fields()); size > MaxSend {
			t.Errorf("%s: %d bytes", name, size)
		}
	}
}

// Any change of any value must be noticed.
func TestChangedFramesAreRefused(t *testing.T) {
	free := map[string]bool{"invite.tor_only_group": true, "invite.admin_only_posting": true} // not signed
	for name, s := range samples(t) {
		raw, err := json.Marshal(s.Fields())
		if err != nil {
			t.Fatal(err)
		}
		var paths []string
		count := func(f any) (total int) {
			walk(f, "", func(string, func(any)) { total++ }, nil)
			return
		}
		var first any
		_ = json.Unmarshal(raw, &first)
		n := count(first)
		for i := range n {
			for variant := range 6 {
				var f any
				_ = json.Unmarshal(raw, &f)
				at, path, changed := 0, "", false
				walk(f, "", func(p string, set func(any)) {
					if at == i {
						path, changed = p, true
						_ = set
					}
					at++
				}, func(p string, value any, set func(any)) {
					if p == path && changed {
						if now, ok := mutate(value, variant); ok {
							set(now)
						} else {
							changed = false
						}
					}
				})
				if !changed {
					continue
				}
				paths = append(paths, path)
				parsed, err := parseSigned(f.(Fields))
				if err != nil || parsed.Verify(sampleKey(t, name)) != nil || free[name+"."+path] {
					continue
				}
				// Kept only if nothing changed in what was understood.
				if !reflect.DeepEqual(parsed, s) {
					t.Errorf("%s: %s variant %d was accepted: %v", name, path, variant, f)
				}
			}
		}
		if len(paths) < 2*n {
			t.Errorf("%s: %d changes of %d values", name, len(paths), n)
		}
	}
}

// walk visits every value; first counts them, then offers them for change.
func walk(value any, path string, first func(string, func(any)), second func(string, any, func(any))) {
	visit := func(p string, v any, set func(any)) {
		if first != nil {
			first(p, set)
		}
		if second != nil {
			second(p, v, set)
		}
		walk(v, p, first, second)
	}
	switch v := value.(type) {
	case map[string]any:
		names := make([]string, 0, len(v))
		for name := range v {
			names = append(names, name)
		}
		slices.Sort(names)
		for _, name := range names {
			visit(strings.TrimPrefix(path+"."+name, "."), v[name], func(now any) { v[name] = now })
		}
	case []any:
		for i := range v {
			visit(fmt.Sprintf("%s[%d]", path, i), v[i], func(now any) { v[i] = now })
		}
	}
}

func mutate(value any, variant int) (any, bool) {
	switch v := value.(type) {
	case string:
		switch variant {
		case 0:
			return v + "A", true
		case 1:
			return "", v != ""
		case 2:
			if v == "" {
				return nil, false
			}
			b := []byte(v)
			// Another character of the same alphabet.
			if b[0] == '1' {
				b[0] = '2'
			} else {
				b[0] = '1'
			}
			return string(b), true
		case 3:
			return nil, true
		case 4:
			return 5.0, true
		case 5:
			return v + "\n", true
		}
	case float64:
		switch variant {
		case 0:
			return v + 1, true
		case 1:
			return v + 0.5, true
		case 2:
			return -v - 1, true
		case 3:
			return nil, true
		case 4:
			return fmt.Sprint(v), true
		case 5:
			return math.Pow(2, 60), true
		}
	case bool:
		switch variant {
		case 0:
			return !v, true
		case 1:
			return fmt.Sprint(v), true
		case 2:
			return nil, true
		}
	case nil:
		switch variant {
		case 0:
			return strings.Repeat("a", 64), true
		case 1:
			return 3.0, true
		}
	case map[string]any:
		switch variant {
		case 0:
			return map[string]any{}, true
		case 1:
			return []any{}, true
		case 2:
			return nil, true
		}
	case []any:
		switch variant {
		case 0:
			return []any{}, true
		case 1:
			return append(slices.Clone(v), v...), len(v) > 0
		case 2:
			return map[string]any{}, true
		case 3:
			return v[1:], len(v) > 0
		}
	}
	return nil, false
}

func TestDecodeIsStrict(t *testing.T) {
	for _, bad := range []string{
		"", "null", "[]", `"x"`, "1", "{", `{"a":1}{`, `{"a":1} x`, `{"a":1,"a":2}`, `{"a":{"b":1,"b":1}}`, `{"a":[{"b":1,"b":1}]}`,
		"{\"a\":\"\xff\"}", strings.Repeat(`{"a":`, 20) + "1" + strings.Repeat("}", 20), strings.Repeat("[", 5000), `{"a":` + strings.Repeat(" ", MaxWire) + `1}`,
		`{"a":01}`, `{"a":NaN}`, `{a:1}`, `{"a":1,}`,
	} {
		if f, err := Decode([]byte(bad)); err == nil {
			t.Errorf("%.40q: %v", bad, f)
		}
	}
	if f, err := Decode([]byte(` {"a":[1,{"b":null}],"c":"\u0000"} `)); err != nil || len(f) != 2 {
		t.Error(f, err)
	}
	for text, want := range map[string]int64{"0": 0, "1": 1, "9007199254740992": 1 << 53} {
		if n, ok := whole(json.Number(text)); !ok || n != want {
			t.Error(text)
		}
	}
	for _, bad := range []any{json.Number("1.0"), json.Number("1e3"), json.Number("-1"), json.Number("-0"), json.Number("9007199254740993"), json.Number("01"),
		1.5, -1.0, math.NaN(), math.Inf(1), float64(1<<53) * 2, "1", nil, true, int64(-1)} {
		if n, ok := whole(bad); ok {
			t.Error(bad, n)
		}
	}
}

// A frame that is refused for its form must not be taken for one of another suite
// or kind, which the caller may keep a place for.
func TestRefusals(t *testing.T) {
	s := samples(t)
	frame := func(name string) Fields {
		raw, _ := json.Marshal(s[name].Fields())
		var f Fields
		_ = json.Unmarshal(raw, &f)
		return f
	}
	with := func(name, key string, value any) Fields {
		f := frame(name)
		f[key] = value
		return f
	}
	v2 := crypto.GroupCryptoSuiteV2
	for what, c := range map[string]struct {
		f    Fields
		want error
	}{
		"event v2":              {with("event", "crypto_suite", v2), ErrSuite},
		"invite v2":             {with("invite", "crypto_suite", v2), ErrSuite},
		"package v2":            {with("package", "suite", v2), ErrSuite},
		"unknown kind":          {with("event", "kind", "mls_commit"), ErrKind},
		"unknown type":          {with("event", "type", "group_event_v2"), ErrUnsupported},
		"succession":            {Fields{"type": "group_succession_claim_v1"}, ErrUnsupported},
		"join":                  {Fields{"type": "group_join_request_v1"}, ErrUnsupported},
		"no type":               {Fields{}, ErrUnsupported},
		"title of lines":        {with("invite", "title", "A\nB"), ErrFrame},
		"long title":            {with("invite", "title", strings.Repeat("😀", 81)), ErrFrame},
		"blank title":           {with("invite", "title", " \t"), ErrFrame},
		"nul":                   {with("invite", "description", "a\x00"), ErrFrame},
		"big ciphertext":        {with("event", "ciphertext", base64.StdEncoding.EncodeToString(make([]byte, MaxPlaintext+17))), ErrFrame},
		"short ciphertext":      {with("event", "ciphertext", base64.StdEncoding.EncodeToString(make([]byte, 15))), ErrFrame},
		"unpadded key":          {with("event", "author_signing_key", strings.TrimRight(newKeys(t, 1).Public(), "=")), ErrFrame},
		"foreign device":        {with("event", "author_device_id", strings.Repeat("1", 64)), ErrFrame},
		"first with one before": {with("event", "author_sequence", 1.0), ErrFrame},
		"no epochs":             {with("request", "requested_epochs", []any{}), ErrFrame},
		"same epoch twice":      {with("request", "requested_epochs", []any{2.0, 2.0}), ErrFrame},
		"v2 unsigned":           {func() Fields { f := with("sync", "supports_v2", true); delete(f, "signature"); return f }(), ErrFrame},
		"page beyond":           {with("roster", "page_index", 1.0), ErrFrame},
		"many pages":            {with("roster", "total_pages", 41.0), ErrFrame},
	} {
		if _, err := Parse(c.f); !errors.Is(err, c.want) {
			t.Errorf("%s: %v, want %v", what, err, c.want)
		}
	}
	events := make([]any, MaxSyncEvents+1)
	for i := range events {
		events[i] = frame("event")
	}
	batch := Fields{"type": TypeSyncBatch, "version": 1.0, "request_id": "r", "group_id": "g", "events": events}
	if _, err := Parse(batch); err == nil {
		t.Error("too many events")
	}
	// One bad event does not hide the others, and one of another group is bad.
	other := frame("event")
	other["group_id"] = "h"
	batch["events"] = []any{frame("event"), other, Fields{"type": "x"}, with("event", "crypto_suite", v2)}
	b, err := ParseSyncBatch(batch)
	if err != nil || len(b.Events) != 1 || b.Skipped != 3 {
		t.Errorf("%+v %v", b, err)
	}
	// A block is what its name says.
	data := bytes.Repeat([]byte{1}, 100)
	block := AttachmentBlock{"r", "g", strings.Repeat("a", 64), sum(string(data)), data}
	if _, err := Parse(block.Fields()); err != nil {
		t.Error(err)
	}
	block.Data = append(data, 1)
	if _, err := Parse(block.Fields()); err == nil {
		t.Error("another block")
	}
}

func TestEventMadeHere(t *testing.T) {
	e := samples(t)["event"].(Event)
	secret := bytes.Repeat([]byte{7}, 32)
	if content, err := e.Open(secret); err != nil || content["text"] != "привет" {
		t.Fatal(content, err)
	}
	owner := newKeys(t, 1)
	draft := Event{GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}}
	a, errA := draft.Seal(owner.Signer, secret, []byte("{}"))
	b, errB := draft.Seal(owner.Signer, secret, []byte("{}"))
	if errA != nil || errB != nil || a.Nonce == b.Nonce || a.ID == b.ID {
		t.Fatal("the same nonce", errA, errB)
	}
	for what, bad := range map[string]Event{
		"kind":       {GroupID: "g", Epoch: 1, Kind: "x", Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}},
		"first":      {GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 2, Clock: Clock{1, 0}},
		"group":      {GroupID: "", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}},
		"stranger":   {GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: "x", Sequence: 1, Clock: Clock{1, 0}},
		"tombstone":  {GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}, Tombstone: true},
		"clock":      {GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1},
		"long clock": {GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, maxLogical + 1}},
	} {
		if _, err := bad.Seal(owner.Signer, secret, []byte("{}")); err == nil {
			t.Error(what)
		}
	}
	if _, err := draft.Seal(owner.Signer, secret[:31], []byte("{}")); err == nil {
		t.Error("short secret")
	}
	if _, err := draft.Seal(owner.Signer, secret, make([]byte, MaxPlaintext+1)); err == nil {
		t.Error("long content")
	}
	// What is left of a deleted event proves nothing.
	raw, _ := json.Marshal(e.Bury().Fields())
	var f Fields
	_ = json.Unmarshal(raw, &f)
	buried, err := ParseEvent(f)
	if err != nil || !buried.Tombstone || buried.ID != e.ID || buried.Ciphertext != "" || buried.Verify(owner.pub()) == nil {
		t.Fatal(buried, err)
	}
	if _, err := buried.Open(secret); err == nil {
		t.Error("opened a tombstone")
	}
}

func TestOrder(t *testing.T) {
	e := func(p, l int64, d string, s int64, id string) Event {
		return Event{Clock: Clock{p, l}, Device: d, Sequence: s, ID: id}
	}
	sorted := []Event{e(1, 0, "b", 9, "z"), e(1, 1, "a", 9, "z"), e(2, 0, "a", 1, "z"), e(2, 0, "a", 2, "a"), e(2, 0, "b", 1, "a"), e(2, 0, "b", 1, "b")}
	for i := range sorted {
		for j := range sorted {
			if got := sorted[i].Compare(sorted[j]); (got < 0) != (i < j) || (got > 0) != (i > j) {
				t.Error(i, j, got)
			}
		}
	}
	if c := (Clock{math.MaxInt64, maxLogical}).Tick(0); c != (Clock{math.MaxInt64, maxLogical}) {
		t.Error(c)
	}
}

func seeds(f *testing.F) {
	v := load(f)
	for _, frame := range slices.Concat(v.Events, v.Invites, v.Transitions, v.Control, v.Rosters, v.Unsigned) {
		f.Add([]byte(frame.Wire))
	}
	for _, s := range samples(f) {
		raw, _ := json.Marshal(s.Fields())
		f.Add(raw)
	}
	data := []byte("0123456789abcdef")
	for _, frame := range []Frame{
		AttachmentBlock{"r", "g", strings.Repeat("a", 64), sum(string(data)), data},
		TypingNote{"g", strings.Repeat("a", 64), true, 5},
		samples(f)["event"].(Event).Bury(),
	} {
		raw, _ := json.Marshal(frame.Fields())
		f.Add(raw)
	}
}

// FuzzParse: what was understood can be written and is understood the same again.
func FuzzParse(f *testing.F) {
	seeds(f)
	f.Fuzz(func(t *testing.T, raw []byte) {
		var loose Fields
		if json.Unmarshal(raw, &loose) != nil {
			return
		}
		frame, err := Parse(loose)
		if strict, errStrict := Decode(raw); errStrict == nil {
			other, errOther := Parse(strict)
			// Numbers such as 1e3 are whole to the session only.
			if errOther == nil && (err != nil || !reflect.DeepEqual(frame, other)) {
				t.Fatalf("%v\n%+v\n%+v", err, frame, other)
			}
		}
		if transition, err := ParseTransition(loose); err == nil {
			again(t, transition, func(f Fields) (Transition, error) { return ParseTransition(f) })
		}
		if err != nil {
			return
		}
		again(t, frame, Parse)
		if s, ok := frame.(signed); ok {
			_ = s.canonical()
			if s.Verify(make([]byte, 32)) == nil {
				t.Fatal("verified")
			}
		}
	})
}

func again[T Frame](t *testing.T, frame T, parse func(Fields) (T, error)) {
	t.Helper()
	raw, err := json.Marshal(frame.Fields())
	if err != nil {
		t.Fatal(err)
	}
	fields, err := Decode(raw)
	if err != nil {
		if len(raw) > MaxWire {
			return
		}
		t.Fatal(err)
	}
	same, err := parse(fields)
	if err != nil || !reflect.DeepEqual(same, frame) {
		if batch, ok := any(frame).(SyncBatch); ok {
			batch.Skipped = 0
			if reflect.DeepEqual(any(same), any(batch)) {
				return
			}
		}
		t.Fatalf("%v\n%+v\n%+v", err, frame, same)
	}
}

func FuzzDecode(f *testing.F) {
	seeds(f)
	f.Add([]byte(`{"a":1,"a":2}`))
	f.Fuzz(func(t *testing.T, raw []byte) {
		fields, err := Decode(raw)
		if err != nil {
			return
		}
		var loose Fields
		if json.Unmarshal(raw, &loose) != nil || len(loose) != len(fields) {
			t.Fatalf("%q", raw)
		}
	})
}

// FuzzOpen: content of any author is data until it was checked.
func FuzzOpen(f *testing.F) {
	owner := newKeys(f, 1)
	secret := bytes.Repeat([]byte{7}, 32)
	f.Add([]byte(`{"text":"x"}`))
	f.Add([]byte(`{"attachments":[{"blocks":[{"index":0}]}]}`))
	f.Add([]byte("\xff"))
	f.Fuzz(func(t *testing.T, content []byte) {
		e, err := Event{GroupID: "g", Epoch: 1, Kind: Message, Fingerprint: owner.fingerprint, Sequence: 1, Clock: Clock{1, 0}}.Seal(owner.Signer, secret, content)
		if err != nil {
			if len(content) <= MaxPlaintext {
				t.Fatal(err)
			}
			return
		}
		got, err := e.Open(secret)
		want, errWant := Decode(content)
		if (err == nil) != (errWant == nil) || err == nil && !reflect.DeepEqual(got, want) {
			t.Fatal(err, errWant)
		}
	})
}

func FuzzQuote(f *testing.F) {
	f.Add("a/b\"\\\n\x01я😀")
	f.Fuzz(func(t *testing.T, text string) {
		text = strings.ToValidUTF8(text, "?")
		var back string
		if err := json.Unmarshal([]byte(quote(text)), &back); err != nil || back != text {
			t.Fatalf("%q %q %v", text, back, err)
		}
		if n := len(utf16.Encode([]rune(text))); n != units(text) {
			t.Fatal(n, units(text))
		}
	})
}
