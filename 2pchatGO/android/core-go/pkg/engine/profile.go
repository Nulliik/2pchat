package engine

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"twopchat/core/pkg/session"
)

// Profiles use the Kotlin client's profile_avatar_share and profile_request.
// A profile is sent to saved contacts only and accepted from them, and from a
// request as what it states of itself (see StatedProfile). It is a decoration:
// identity is always the fingerprint.
const (
	typeProfile        = "profile_avatar_share"
	typeProfileRequest = "profile_request"

	maxProfileName   = 48  // runes
	maxProfileAbout  = 300 // runes
	maxAvatar        = 256 << 10
	maxProfileFrames = 16 // per session
	maxStatedFrames  = 2  // per session of a request
	profileAnswerGap = 30 * time.Second
)

// KindProfile reports that a contact's profile changed; read it with PeerProfile.
const KindProfile = "profile"

// Profile is what a user shows to contacts. Avatar is a JPEG or PNG image.
type Profile struct {
	Name   string `json:"name"`
	About  string `json:"about"`
	Avatar []byte `json:"avatar,omitempty"`
}

func (p Profile) empty() bool { return p.Name == "" && p.About == "" && len(p.Avatar) == 0 }

func (p Profile) equal(q Profile) bool {
	return p.Name == q.Name && p.About == q.About && bytes.Equal(p.Avatar, q.Avatar)
}

// profileText drops invisible characters and limits the length, so a name
// cannot disguise or stretch the list it is shown in.
func profileText(text string, limit int, lines bool) string {
	if !utf8.ValidString(text) {
		return ""
	}
	text = strings.Map(func(r rune) rune {
		switch {
		case r == '\n' && lines:
			return r
		case unicode.IsControl(r), unicode.Is(unicode.Cf, r) && r != '‍':
			return -1
		case unicode.IsSpace(r):
			return ' '
		}
		return r
	}, text)
	text = strings.TrimSpace(text)
	if runes := []rune(text); len(runes) > limit {
		text = strings.TrimSpace(string(runes[:limit]))
	}
	return text
}

func validAvatar(data []byte) bool {
	return len(data) <= maxAvatar && (bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) ||
		bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")))
}

// SetProfile replaces this device's profile and sends it to connected contacts.
func (e *Engine) SetProfile(profile Profile) error {
	profile.Name = profileText(profile.Name, maxProfileName, false)
	profile.About = profileText(profile.About, maxProfileAbout, true)
	if len(profile.Avatar) != 0 && !validAvatar(profile.Avatar) {
		return ErrFile
	}
	profile.Avatar = bytes.Clone(profile.Avatar)
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.closed {
		return ErrClosed
	}
	if e.profileSet && profile.equal(e.profile) {
		return nil
	}
	e.profile, e.profileSet = profile, true
	for _, p := range e.peers {
		if p.contact && p.online() {
			e.shareProfileLocked(p, p.session)
		}
	}
	return nil
}

// shareProfileLocked sends the profile on s unless the peer has it: it may
// carry a picture, and sessions come and go. An emptied profile is sent too if
// the peer may still show the old one. Callers hold e.mu.
func (e *Engine) shareProfileLocked(p *peer, s *session.Session) {
	peer, digest := e.profileMark(p.fingerprint), e.profileDigest()
	known, shown := e.shared[peer]
	if !e.profileSet || e.profile.empty() && !shown || known == digest {
		return
	}
	fields := map[string]any{
		"type": typeProfile, "nickname": e.profile.Name, "about_me": e.profile.About, "fingerprint": e.Fingerprint,
	}
	// A picture waits a little: messages go first.
	wait := time.Duration(0)
	if len(e.profile.Avatar) != 0 {
		fields["avatar_base64"] = base64.StdEncoding.EncodeToString(e.profile.Avatar)
		if wait = e.cfg.AvatarDelay; p.route != Direct {
			wait *= 3
		}
	}
	if known == "" {
		e.shared[peer] = profileOffered
	}
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		select {
		case <-time.After(wait):
		case <-s.Done():
			return
		}
		// Not in the order of other frames, which must not wait for it, but in
		// the order of changes.
		p.profileMu.Lock()
		defer p.profileMu.Unlock()
		e.mu.Lock()
		stale := e.profileDigest() != digest || e.shared[peer] == digest
		e.mu.Unlock()
		if stale {
			return
		}
		if _, err := s.SendReliable(fields); err != nil {
			return
		}
		e.mu.Lock()
		defer e.mu.Unlock()
		if !e.closed && p.contact {
			e.shared[peer] = digest
			e.saveShared()
		}
	}()
}

// profileOffered stands for a profile the peer may have got or not.
const profileOffered = "?"

// profilesFile remembers which contacts got which profile. Names and contents
// are hashed with a key of the identity.
const profilesFile = "engine-profiles.json"

func (e *Engine) mark(label string, data ...[]byte) string {
	mac := hmac.New(sha256.New, e.profileKey)
	mac.Write([]byte(label))
	for _, part := range data {
		var size [8]byte
		binary.BigEndian.PutUint64(size[:], uint64(len(part)))
		mac.Write(size[:])
		mac.Write(part)
	}
	return hex.EncodeToString(mac.Sum(nil)[:16])
}

func (e *Engine) profileMark(fingerprint string) string { return e.mark("peer", []byte(fingerprint)) }

func (e *Engine) profileDigest() string {
	return e.mark("profile", []byte(e.profile.Name), []byte(e.profile.About), e.profile.Avatar)
}

func (e *Engine) forgetProfileLocked(fingerprint string) {
	if peer := e.profileMark(fingerprint); e.shared[peer] != "" {
		delete(e.shared, peer)
		e.saveShared()
	}
}

func (e *Engine) loadShared() {
	mac := hmac.New(sha256.New, e.identity.Private.Bytes())
	mac.Write([]byte("2pchat-shared-profiles"))
	e.profileKey = mac.Sum(nil)
	e.shared = map[string]string{}
	if e.cfg.StateDir == "" {
		return
	}
	data, err := os.ReadFile(filepath.Join(e.cfg.StateDir, profilesFile))
	if err != nil || len(data) > 1<<20 {
		return
	}
	var stored map[string]string
	if json.Unmarshal(data, &stored) == nil && stored != nil {
		e.shared = stored
	}
}

func (e *Engine) saveShared() {
	if data, err := json.Marshal(e.shared); err == nil {
		e.saveState(profilesFile, data)
	}
}

// RequestProfile asks a contact whose profile this device does not have.
func (e *Engine) RequestProfile(fingerprint string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	p := e.peers[fingerprint]
	if e.closed || p == nil || !p.contact || !p.online() {
		return ErrOffline
	}
	e.requestProfileLocked(p, p.session)
	return nil
}

// requestProfileLocked asks a peer that became a contact during its session:
// what it sent before was not accepted. Callers hold e.mu.
func (e *Engine) requestProfileLocked(p *peer, s *session.Session) {
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		p.sendMu.Lock()
		defer p.sendMu.Unlock()
		_, _ = s.SendReliable(map[string]any{"type": typeProfileRequest, "fingerprint": e.Fingerprint})
	}()
}

// PeerProfile returns the last profile a contact sent in this run.
func (e *Engine) PeerProfile(fingerprint string) Profile {
	e.mu.Lock()
	defer e.mu.Unlock()
	if p := e.peers[fingerprint]; p != nil {
		return p.profile
	}
	return Profile{}
}

// receiveProfile handles profile frames and reports whether msg was one.
func (e *Engine) receiveProfile(p *peer, s *session.Session, msg map[string]any) bool {
	switch msg["type"] {
	case typeProfileRequest:
		e.mu.Lock()
		if !e.closed && p.contact && p.session == s && time.Since(p.profileAnswered) >= profileAnswerGap {
			p.profileAnswered = time.Now()
			// It says that it does not have it.
			delete(e.shared, e.profileMark(p.fingerprint))
			e.shareProfileLocked(p, s)
		}
		e.mu.Unlock()
	case typeProfile:
		str := func(key string) string { value, _ := msg[key].(string); return value }
		profile := Profile{
			Name:  profileText(str("nickname"), maxProfileName, false),
			About: profileText(str("about_me"), maxProfileAbout, true),
		}
		if encoded := str("avatar_base64"); encoded != "" && len(encoded) <= base64.StdEncoding.EncodedLen(maxAvatar) {
			if data, err := base64.StdEncoding.DecodeString(encoded); err == nil && validAvatar(data) {
				profile.Avatar = data
			}
		}
		e.mu.Lock()
		if p.request && !p.personalLocked() {
			e.receiveStatedLocked(p, s, profile)
			return true
		}
		changed := !e.closed && p.contact && p.session == s && p.profileFrames < maxProfileFrames && !p.profile.equal(profile)
		if changed {
			p.profileFrames++
			p.profile = profile
		}
		e.mu.Unlock()
		if changed {
			e.bus.publish(Event{Kind: KindProfile, Peer: p.fingerprint})
		}
	default:
		return false
	}
	return true
}

// receiveStatedLocked keeps the name and picture a request states of itself
// and reports the request again, so the application shows them. It unlocks
// e.mu.
func (e *Engine) receiveStatedLocked(p *peer, s *session.Session, profile Profile) {
	profile.About = ""
	changed := !e.closed && p.session == s && p.profileFrames < maxStatedFrames && !p.stated.equal(profile)
	if changed {
		p.profileFrames++
		p.stated = profile
	}
	route := p.route
	e.mu.Unlock()
	if changed {
		e.bus.publish(Event{Kind: KindRequest, Peer: p.fingerprint, State: "open", Route: route})
	}
}

// StatedProfile returns the name and picture an open request gave of itself.
// Nothing proves them: whoever found the search address may claim any name.
func (e *Engine) StatedProfile(fingerprint string) Profile {
	e.mu.Lock()
	defer e.mu.Unlock()
	if p := e.peers[fingerprint]; p != nil && p.request && !p.personalLocked() && p.online() {
		return p.stated
	}
	return Profile{}
}
