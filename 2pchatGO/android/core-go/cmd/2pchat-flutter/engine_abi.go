package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"sync"
	"time"
	"unsafe"

	"twopchat/core/pkg/backup"
	"twopchat/core/pkg/crypto"
	"twopchat/core/pkg/engine"
	"twopchat/core/pkg/group"
	"twopchat/core/pkg/preview"
	"twopchat/core/pkg/update"
)

// One engine per process and profile. The token changes on every open so a
// late call from a previous engine fails instead of reaching the new one.
var (
	engineLife  sync.Mutex // serializes open and close
	engineMu    sync.RWMutex
	engineCur   *engine.Engine
	engineToken uint64
)

// The frames of the animated sticker that is being made.
var (
	animationMu sync.Mutex
	animation   *engine.Animation
)

type engineRequest struct {
	Command    string                    `json:"command"`
	Token      uint64                    `json:"token"`
	Profile    string                    `json:"profile"`
	Route      engine.Route              `json:"route"`
	Proxy      string                    `json:"proxy"`
	Peer       string                    `json:"peer"`
	Endpoint   string                    `json:"endpoint"`
	ID         string                    `json:"id"`
	Text       string                    `json:"text"`
	Receipt    bool                      `json:"receipt"`
	Typing     bool                      `json:"typing"`
	Restricted bool                      `json:"restricted"`
	Contacts   []engine.Contact          `json:"contacts"`
	Blocked    []string                  `json:"blocked"`
	PID        uint32                    `json:"pid"`
	Trackers   []string                  `json:"trackers"`
	Name       string                    `json:"name"`
	Code       string                    `json:"code"`
	Bootstrap  string                    `json:"bootstrap"`
	UDPRelay   string                    `json:"udpRelay"`
	SearchID   uint64                    `json:"searchId"`
	Endpoints  []string                  `json:"endpoints"`
	Enabled    bool                      `json:"enabled"`
	Routes     []engine.Route            `json:"routes"`
	Seed       []byte                    `json:"seed"`
	Outgoing   bool                      `json:"outgoing"`
	Path       string                    `json:"path"`
	Meta       string                    `json:"meta"`
	Data       []byte                    `json:"data"`
	Version    int64                     `json:"version"`
	ReplyTo    string                    `json:"replyTo"`
	ReplyText  string                    `json:"replyText"`
	Kind       string                    `json:"kind"`
	Control    string                    `json:"control"`
	Caption    string                    `json:"caption"`
	Emoji      string                    `json:"emoji"`
	Sizes      []int                     `json:"sizes"`
	Config     []byte                    `json:"config"`
	Handle     int64                     `json:"handle"`
	Album      engine.Album              `json:"album"`
	OneTime    bool                      `json:"oneTime"`
	Width      int                       `json:"width"`
	Height     int                       `json:"height"`
	Millis     int                       `json:"millis"`
	Dim        int                       `json:"dim"`
	Blur       bool                      `json:"blur"`
	Pack       engine.StickerPack        `json:"pack"`
	File       preview.AttachmentCommand `json:"file"`
	GroupKey   []byte                    `json:"groupKey"`
	Group      string                    `json:"group"`
	Event      string                    `json:"event"`
	Index      int                       `json:"index"`
	Limit      int                       `json:"limit"`
	Info       group.Info                `json:"info"`
	People     []engine.GroupPerson      `json:"people"`
	Do         engine.GroupCommand       `json:"do"`
	Tor        bool                      `json:"tor"`
}

type engineResponse struct {
	Profile     *engine.Profile          `json:"profile,omitempty"`
	Meta        string                   `json:"meta,omitempty"`
	Link        *engine.LinkPreview      `json:"link,omitempty"`
	Pack        *engine.StickerPack      `json:"pack,omitempty"`
	Handle      int64                    `json:"handle,omitempty"`
	Size        int64                    `json:"size,omitempty"`
	More        bool                     `json:"more,omitempty"`
	Error       string                   `json:"error,omitempty"`
	State       string                   `json:"state,omitempty"`
	Endpoint    string                   `json:"endpoint,omitempty"`
	ID          string                   `json:"id,omitempty"`
	Data        []byte                   `json:"data,omitempty"`
	Token       uint64                   `json:"token,omitempty"`
	Fingerprint string                   `json:"fingerprint,omitempty"`
	Port        int                      `json:"port,omitempty"`
	Peers       []engine.PeerStatus      `json:"peers,omitempty"`
	Cursor      uint64                   `json:"cursor,omitempty"`
	Events      []engine.Event           `json:"events,omitempty"`
	Trackers    *preview.TrackerResults  `json:"trackerResults,omitempty"`
	DHT         *preview.DHTResults      `json:"dhtResults,omitempty"`
	RouteKey    *engine.RouteKeyMaterial `json:"routeKey,omitempty"`
	Traffic     []engine.Traffic         `json:"traffic,omitempty"`
	Groups      *engine.GroupList        `json:"groups,omitempty"`
	Group       *engine.GroupDetails     `json:"group,omitempty"`
	Posts       []engine.GroupPost       `json:"posts,omitempty"`
	Changes     []engine.GroupChange     `json:"changes,omitempty"`
	Update      *update.Release          `json:"update,omitempty"`
	Code        string                   `json:"code,omitempty"`
	Requests    []string                 `json:"requests,omitempty"`
	Attempts    []engine.Attempt         `json:"attempts,omitempty"`
}

func errorCode(err error) string {
	if code := engine.GroupErrorCode(err); code != "" {
		return code
	}
	for _, known := range []error{engine.ErrClosed, engine.ErrRoute, engine.ErrPeer, engine.ErrOffline,
		engine.ErrSend, engine.ErrSearch, engine.ErrFile, engine.ErrCode, engine.ErrNotFound, preview.ErrText, preview.ErrProfile, preview.ErrTracker, engine.ErrLink,
		preview.ErrTrackerWait, preview.ErrAttachment, preview.ErrDHT, preview.ErrDHTWait, preview.ErrBusy,
		backup.ErrPassword, backup.ErrBackup, update.ErrSignature, update.ErrUpdate,
		engine.ErrSpeechDownload, engine.ErrSpeechCanceled} {
		if errors.Is(err, known) {
			return known.Error()
		}
	}
	return "engine"
}

func openEngine(seed []byte, stateDir string) engineResponse {
	engineLife.Lock()
	defer engineLife.Unlock()
	engineMu.Lock()
	old := engineCur
	engineCur = nil
	engineMu.Unlock()
	if old != nil {
		old.Close()
	}
	e, err := engine.Open(seed, engine.Config{StateDir: stateDir})
	if err != nil {
		return engineResponse{Error: "open"}
	}
	engineMu.Lock()
	engineCur = e
	engineToken++
	token := engineToken
	engineMu.Unlock()
	return engineResponse{Token: token, Fingerprint: e.Fingerprint, Code: e.SearchCode()}
}

func closeEngine(token uint64) {
	engineLife.Lock()
	defer engineLife.Unlock()
	engineMu.Lock()
	if token != engineToken || engineCur == nil {
		engineMu.Unlock()
		return
	}
	e := engineCur
	engineCur = nil
	engineMu.Unlock()
	e.Close()
}

func currentEngine(token uint64) *engine.Engine {
	engineMu.RLock()
	defer engineMu.RUnlock()
	if token != engineToken {
		return nil
	}
	return engineCur
}

func engineDispatch(req engineRequest) engineResponse {
	switch req.Command {
	case "open":
		seed, err := preview.LoadStoredSeed(req.Profile)
		if err != nil {
			return engineResponse{Error: "profile"}
		}
		defer crypto.Zeroize(seed)
		return openEngine(seed, req.Profile)
	case "close":
		closeEngine(req.Token)
		return engineResponse{}
	case "encodePicture":
		data, err := engine.EncodePicture(req.Data, req.Kind)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "animationStart":
		animationMu.Lock()
		animation = &engine.Animation{}
		animationMu.Unlock()
		return engineResponse{}
	case "animationFrame":
		animationMu.Lock()
		defer animationMu.Unlock()
		if animation == nil {
			return engineResponse{Error: "request"}
		}
		more, err := animation.Add(req.Data, req.Width, req.Height, req.Millis)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{More: more}
	case "animationEnd":
		animationMu.Lock()
		made := animation
		animation = nil
		animationMu.Unlock()
		if made == nil {
			return engineResponse{Error: "request"}
		}
		data, err := made.Encode()
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "hashCode":
		data, err := engine.HashCode(req.Text, req.Data)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "mediaClose":
		dropMedia(req.Handle)
		return engineResponse{}
	case "muxVoice":
		data, err := engine.MuxM4A(req.Config, req.Width, req.Data, req.Sizes)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "backupBegin", "backupData", "backupEnd", "backupCancel":
		return writeBackup(req)
	case "restoreOpen", "restoreNext", "restoreRead", "restoreState", "restoreDone", "restoreClose":
		return readBackup(req)
	case "routeKey":
		key, err := engine.RouteKey(req.Route, req.Seed)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{RouteKey: &key}
	}
	e := currentEngine(req.Token)
	if e == nil {
		return engineResponse{Error: "closed"}
	}
	var err error
	switch req.Command {
	case "startRoute":
		port, err := e.StartRoute(req.Route, req.Proxy)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Port: port}
	case "stopRoute":
		e.StopRoute(req.Route)
	case "setRoutes":
		err = e.SetRoutes(req.Routes)
	case "superviseRoute":
		err = e.SuperviseRoute(req.Route, req.PID)
	case "contacts":
		if err = e.SetBlocked(req.Blocked); err == nil {
			err = e.SetContacts(req.Contacts)
		}
	case "pair":
		err = e.AllowPairing(req.Peer)
	case "discoverable":
		err = e.SetDiscoverable(req.Route, req.Name, req.Trackers, req.Endpoint, req.UDPRelay)
	case "findAddress":
		peer, err := e.FindAddress(req.Route, req.Trackers, req.Name, req.Code, req.Endpoint, req.UDPRelay, req.SearchID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Fingerprint: peer}
	case "requests":
		return engineResponse{Requests: e.Requests()}
	case "statedProfile":
		profile := e.StatedProfile(req.Peer)
		return engineResponse{Profile: &profile}
	case "declineRequest":
		err = e.DeclineRequest(req.Peer)
	case "connect":
		err = e.Connect(context.Background(), req.Peer, req.Route, req.Endpoint)
	case "send":
		if req.Receipt {
			err = e.SendReceipt(req.Peer, req.ID)
		} else {
			err = e.SendMessage(req.Peer, engine.Message{ID: req.ID, Text: req.Text, ReplyTo: req.ReplyTo, ReplyText: req.ReplyText, OneTime: req.OneTime})
		}
	case "control":
		err = e.SendControl(req.Peer, engine.Control{Kind: req.Kind, ID: req.ID, Text: req.Text, Control: req.Control, Version: req.Version, Own: req.Outgoing})
	case "filePrepare":
		meta, err := e.PrepareLabeledFile(req.Path, engine.FileLabel{Name: req.Name, Caption: req.Caption, Album: req.Album, OneTime: req.OneTime}, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "filePrepareData":
		meta, err := e.PrepareLabeledData(req.Data, engine.FileLabel{Name: req.Name, Caption: req.Caption, Emoji: req.Emoji, Album: req.Album, OneTime: req.OneTime}, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "filePrepareDraft":
		d := draft(req.Handle)
		if d == nil {
			return engineResponse{Error: errorCode(engine.ErrFile)}
		}
		meta, err := e.PrepareDraft(d, engine.FileLabel{Name: req.Name, Caption: req.Caption, OneTime: req.OneTime}, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "traffic":
		return engineResponse{Traffic: e.Traffic()}
	case "portMapping":
		state, endpoint := e.PortMapping()
		return engineResponse{State: state, Endpoint: endpoint}
	case "attempts":
		return engineResponse{Attempts: e.Attempts(req.Peer)}
	case "publicEndpoint":
		return engineResponse{Endpoint: e.PublicEndpoint()}
	case "setPublicLookup":
		e.SetPublicLookup(req.Enabled)
	case "setPortMapping":
		e.SetPortMapping(req.Enabled)
	case "setUpgrades":
		e.SetUpgrades(req.Enabled)
	case "setGroupAutoReceive":
		err = e.SetGroupAutoReceive(int64(req.Limit) << 20)
	case "requestProfile":
		err = e.RequestProfile(req.Peer)
	case "setProxy":
		err = e.SetProxy(req.Proxy)
	case "wallpaperSend":
		err = e.SendWallpaper(req.Peer, req.Meta, req.Dim, req.Blur)
	case "mediaOpen":
		m, err := e.OpenMedia(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Handle: keepMedia(m), Size: m.Size()}
	case "mediaOpenOneTime":
		m, err := e.OpenOneTimeMedia(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Handle: keepMedia(m), Size: m.Size()}
	case "stickerRead":
		data, err := e.ReadSticker(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "stickerStore":
		meta, err := e.StoreSticker(req.Data)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "stickerPrepare":
		meta, err := e.SendableSticker(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta}, req.Name, req.Text, req.Emoji, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "stickerImport":
		var pack engine.StickerPack
		if req.Path != "" {
			pack, err = e.ImportStickerPackFile(req.Path)
		} else {
			pack, err = e.ImportStickerPack(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		}
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Pack: &pack}
	case "stickerExport":
		meta, err := e.ExportStickerPack(req.Pack, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "verification":
		err = e.SendVerification(req.Peer, req.Kind)
	case "stickerAsk":
		err = e.AskStickerPack(req.Peer, req.ID)
	case "fileSend":
		err = e.SendFile(req.Peer, req.Meta)
	case "fileAccept":
		err = e.AcceptFile(req.Peer, req.Meta)
	case "fileRefuse":
		err = e.RefuseFile(req.Peer, req.ID)
	case "fileCancel":
		err = e.CancelFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
	case "fileForward":
		if req.Group != "" {
			meta, err := e.ForwardGroupFile(req.Group, req.Event, req.Index, engine.FileLabel{Caption: req.Caption, Album: req.Album}, req.ID)
			if err != nil {
				return engineResponse{Error: errorCode(err)}
			}
			return engineResponse{Meta: meta}
		}
		meta, err := e.ForwardFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta}, req.Name, req.ID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: meta}
	case "fileExport":
		err = e.ExportFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta}, req.Path)
	case "fileRead":
		data, err := e.ReadFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "fileReadOneTime":
		data, err := e.ReadOneTimeFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "filePreviewSet":
		defer crypto.Zeroize(req.Data)
		err = e.SetFilePreview(req.Meta, req.Data)
	case "filePreview":
		data, err := e.FilePreview(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "fileDelete":
		err = e.DeleteFile(engine.StoredFile{Peer: req.Peer, Outgoing: req.Outgoing, Meta: req.Meta})
	case "attachment":
		defer crypto.Zeroize(req.File.Data)
		id, data, err := e.Attachment(req.Peer, req.File)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{ID: id, Data: data}
	case "typing":
		err = e.SetTyping(req.Peer, req.Typing)
	case "localEndpoints":
		err = e.SetLocalEndpoints(req.Endpoints)
	case "setForwarding":
		err = e.SetForwarding(req.Peer, req.Restricted)
	case "setProfile":
		err = e.SetProfile(engine.Profile{Name: req.Name, About: req.Text, Avatar: req.Data})
	case "peerProfile":
		profile := e.PeerProfile(req.Peer)
		return engineResponse{Profile: &profile}
	case "nudge":
		e.Nudge()
	case "linkPreview":
		link, err := e.LinkPreview(req.Text, req.Tor)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Link: link}
	case "updateReady":
		return engineResponse{More: update.Key() != nil}
	case "updateCheck":
		found, err := e.CheckUpdate(req.Text, req.Kind, req.Tor)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Update: found}
	case "speechDownload":
		err = e.DownloadSpeechPack(req.Name, req.Path, req.Tor)
	case "speechProgress":
		return engineResponse{Size: e.SpeechPackProgress(req.Name)}
	case "speechCancel":
		e.CancelSpeechPack(req.Name)
	case "updateDownload":
		path, err := e.DownloadUpdate(req.Path, req.Tor)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Meta: path}
	case "updateProgress":
		return engineResponse{Size: e.UpdateProgress()}
	case "updateCancel":
		e.CancelUpdate()
	case "updateUnpack":
		err = e.UnpackUpdate(req.Path, req.Meta)
	case "findTrackers":
		result, err := e.FindTrackers(req.Route, req.Trackers, req.Name, req.Code, req.Endpoint, req.UDPRelay, req.SearchID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Trackers: &result}
	case "findDht":
		result, err := e.FindDHT(req.Bootstrap, req.Name, req.Code, req.Endpoint, req.SearchID)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{DHT: &result}
	case "stopFind":
		e.StopFind(req.Route, req.SearchID)
	case "backupStart":
		err = startBackup(e, req.Path, req.Text)
	case "backupState":
		err = backupState(e)
	case "groupsOpen":
		defer crypto.Zeroize(req.GroupKey)
		err = e.OpenGroups(req.GroupKey)
	case "groups":
		return engineResponse{Groups: e.GroupList()}
	case "group":
		details, err := e.GroupInfo(req.Group)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Group: &details}
	case "groupPosts":
		posts, more, err := e.GroupMessages(req.Group, req.Event, req.Limit)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Posts: posts, More: more}
	case "groupPostsAround":
		posts, more, err := e.GroupMessagesAround(req.Group, req.Event, req.Limit)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Posts: posts, More: more}
	case "groupSearch":
		posts, err := e.GroupSearch(req.Group, req.Text)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Posts: posts}
	case "groupLog":
		changes, err := e.GroupLog(req.Group)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Changes: changes}
	case "groupPicture":
		data, err := e.GroupPicture(req.Group, req.Kind)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "groupCreate":
		id, err := e.GroupCreate(req.Info.Title, req.Name, req.Info, req.Enabled, req.People)
		if err != nil {
			return engineResponse{ID: id, Error: errorCode(err)}
		}
		return engineResponse{ID: id}
	case "groupAccept":
		id, err := e.GroupAccept(req.ID, req.Name, req.Enabled)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{ID: id}
	case "groupDecline":
		err = e.GroupDecline(req.ID, req.Name)
	case "groupDo":
		id, err := e.GroupDo(req.Group, req.Do)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{ID: id}
	case "groupFileRead":
		read := e.ReadGroupFile
		if req.Kind == "sticker" {
			read = e.ReadGroupSticker
		}
		data, err := read(req.Group, req.Event, req.Index)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Data: data}
	case "groupFileOpen":
		m, err := e.OpenGroupFile(req.Group, req.Event, req.Index)
		if err != nil {
			return engineResponse{Error: errorCode(err)}
		}
		return engineResponse{Handle: keepMedia(m), Size: m.Size()}
	case "groupFileExport":
		err = e.ExportGroupFile(req.Group, req.Event, req.Index, req.Path)
	case "snapshot":
		peers, cursor := e.Snapshot()
		return engineResponse{Peers: peers, Cursor: cursor}
	default:
		return engineResponse{Error: "request"}
	}
	if err != nil {
		return engineResponse{Error: errorCode(err)}
	}
	return engineResponse{}
}

func encodeEngine(out engineResponse) *C.char {
	encoded, _ := json.Marshal(out)
	return C.CString(string(encoded))
}

// maxEngineRequest fits the largest picture the application may have drawn.
const maxEngineRequest = 72 << 20

//export EngineCall
func EngineCall(data *C.char, size C.int) *C.char {
	out := engineResponse{Error: "request"}
	if data != nil && size > 0 && size <= maxEngineRequest {
		var req engineRequest
		if json.Unmarshal(C.GoBytes(unsafe.Pointer(data), size), &req) == nil {
			out = engineDispatch(req)
		}
	}
	return encodeEngine(out)
}

// EngineWait blocks until events after cursor exist or timeoutMs passes. Call it
// from one dedicated thread; free the result with PreviewFree.
//
//export EngineWait
func EngineWait(token C.ulonglong, cursor C.ulonglong, timeoutMs C.int) *C.char {
	e := currentEngine(uint64(token))
	if e == nil {
		return encodeEngine(engineResponse{Error: "closed"})
	}
	timeout := time.Duration(max(0, min(int(timeoutMs), 30000))) * time.Millisecond
	events := e.Wait(context.Background(), uint64(cursor), timeout, 256)
	return encodeEngine(engineResponse{Events: events})
}

// EngineOpenSeed opens the engine with a seed unwrapped by the platform key
// store (Android Keystore through JNI). The caller clears seed afterwards.
//
//export EngineOpenSeed
func EngineOpenSeed(seed *C.uchar, size C.int, stateDir *C.char) *C.char {
	if seed == nil || size != crypto.KeySize || stateDir == nil {
		return encodeEngine(engineResponse{Error: "profile"})
	}
	bytes := unsafe.Slice((*byte)(unsafe.Pointer(seed)), int(size))
	return encodeEngine(openEngine(bytes, C.GoString(stateDir)))
}
