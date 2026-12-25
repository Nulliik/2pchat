package discovery

import "testing"

func TestAddressKeyTakesTheWholeCode(t *testing.T) {
	const code = "33f4c118dc9ec33efcc7"
	key, err := DeriveAddressKey("  Anna   Smith ", code)
	if err != nil {
		t.Fatal(err)
	}
	same, _ := DeriveAddressKey("anna smith", code)
	if key != same {
		t.Fatal("the name is not normalized as in the address")
	}
	other, _ := DeriveAddressKey("anna smith", code[:19]+"8")
	short, _ := DeriveRendezvousKey("anna smith", code[:8])
	if key == other || key == short {
		t.Fatal("the key does not depend on the whole code")
	}
	for _, bad := range []string{code[:8], code[:19], code + "0", ""} {
		if _, err := DeriveAddressKey("anna", bad); err == nil {
			t.Fatalf("a key for code %q", bad)
		}
	}
	if _, err := DeriveAddressKey("  ", code); err == nil {
		t.Fatal("a key without a name")
	}
}
