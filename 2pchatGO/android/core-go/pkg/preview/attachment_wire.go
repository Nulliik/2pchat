package preview

import (
	"encoding/base64"
	"strings"
	"unicode"
	"unicode/utf8"

	"twopchat/core/pkg/session"
)

const (
	attachmentField    = "preview_attachment_v1"
	maxAttachmentBytes = 8 * 1024 * 1024
	attachmentChunk    = 32 * 1024
)

type AttachmentCommand struct {
	Action string `json:"action"`
	ID     string `json:"id"`
	Name   string `json:"name"`
	Size   int    `json:"size"`
	Offset int    `json:"offset"`
	Data   []byte `json:"data"`
}

func attachmentFrame(action, id string) map[string]any {
	return map[string]any{"type": string(session.TypeChat), attachmentField: action, "attachment_id": id}
}

func validAttachmentName(name string) bool {
	return len(name) <= 160 && utf8.ValidString(name) && name != "" &&
		name != "." && !strings.HasSuffix(name, ".") && strings.TrimSpace(name) == name &&
		!strings.ContainsAny(name, `<>:"/\|?*`) &&
		strings.IndexFunc(name, func(r rune) bool { return unicode.IsControl(r) || unicode.Is(unicode.Cf, r) }) == -1
}

func attachmentNumber(value any) (int, bool) {
	number, ok := value.(float64)
	if !ok || number < 0 || number > maxAttachmentBytes || number != float64(int(number)) {
		return 0, false
	}
	return int(number), true
}

func decodeAttachmentChunk(value any, size int) ([]byte, bool) {
	encoded, ok := value.(string)
	if !ok || len(encoded) != base64.StdEncoding.EncodedLen(size) || strings.ContainsAny(encoded, "\r\n") {
		return nil, false
	}
	data, err := base64.StdEncoding.Strict().DecodeString(encoded)
	return data, err == nil && len(data) == size
}
