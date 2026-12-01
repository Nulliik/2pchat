package contactpresence

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestBoardLimitsAndExpiresRecords(t *testing.T) {
	board := NewBoard(1)
	now := time.Now()
	board.now = func() time.Time { return now }
	var one, two slot
	two.id[0] = 1
	payload := bytes.Repeat([]byte{42}, wireSize)
	check := func(method, path string, data []byte, want int) []byte {
		t.Helper()
		recorder := httptest.NewRecorder()
		board.ServeHTTP(recorder, httptest.NewRequest(method, path, bytes.NewReader(data)))
		if recorder.Code != want {
			t.Fatalf("%s %s: status %d, want %d", method, path, recorder.Code, want)
		}
		return recorder.Body.Bytes()
	}
	check(http.MethodPost, one.path(), payload, http.StatusMethodNotAllowed)
	check(http.MethodPut, one.path(), append(payload, 42), http.StatusBadRequest)
	check(http.MethodPut, one.path()+"?anything", payload, http.StatusNotFound)
	check(http.MethodPut, one.path(), payload, http.StatusNoContent)
	check(http.MethodPut, two.path(), payload, http.StatusServiceUnavailable)
	if got := check(http.MethodGet, one.path(), nil, http.StatusOK); !bytes.Equal(got, payload) {
		t.Fatal("stored payload changed")
	}
	now = now.Add(boardTTL)
	board.Sweep()
	check(http.MethodGet, one.path(), nil, http.StatusNotFound)
	check(http.MethodPut, two.path(), payload, http.StatusNoContent)
}
