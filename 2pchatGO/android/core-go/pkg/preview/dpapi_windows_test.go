package preview

import (
	"bytes"
	"testing"
)

func TestProtectedHistoryCannotBeMovedToAnotherRow(t *testing.T) {
	body := []byte("an example stored chat message")
	scope := "profile/peer/in/first"
	protected, err := ProtectHistory(true, scope, body)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(protected, body) {
		t.Fatal("protected record contains readable message")
	}
	recovered, err := ProtectHistory(false, scope, protected)
	if err != nil || !bytes.Equal(recovered, body) {
		t.Fatalf("failed to restore original record: %v", err)
	}
	if _, err := ProtectHistory(false, "profile/peer/out/second", protected); err == nil {
		t.Fatal("record opened with another row's scope")
	}
}
