package engine

import (
	"image"
	"image/color"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"testing"
)

// movingPicture is a frame of a smooth, moving picture with a little noise.
func movingPicture(side, frame int, rng *rand.Rand) *image.NRGBA {
	img := image.NewNRGBA(image.Rect(0, 0, side, side))
	for y := range side {
		for x := range side {
			wave := math.Sin(float64(x+frame*4)/17) + math.Cos(float64(y-frame*3)/23)
			noise := rng.IntN(9)
			img.SetNRGBA(x, y, color.NRGBA{clip255(int(128+50*wave) + noise), clip255(x*255/side + noise), clip255(y*255/side + noise), 255})
		}
	}
	return img
}

func TestAnimationFitsIntoASticker(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	a := &Animation{}
	for frame := range maxAnimationFrames {
		img := movingPicture(maxAnimationSide, frame, rng)
		more, err := a.Add(img.Pix, maxAnimationSide, maxAnimationSide, 50)
		if err != nil {
			t.Fatal(err)
		}
		if more != (frame < maxAnimationFrames-1) {
			t.Fatalf("frame %d: %v", frame, more)
		}
	}
	if _, err := a.Add(a.frames[0].img.Pix, maxAnimationSide, maxAnimationSide, 50); err == nil {
		t.Fatal("too many frames")
	}
	out, err := a.Encode()
	if err != nil || !validSticker(out) {
		t.Fatal(err)
	}
	dumpAnimation(t, "moving.webp", out)
	t.Logf("%d bytes", len(out))
}

func dumpAnimation(t *testing.T, name string, data []byte) {
	if dir := os.Getenv("WEBP_DUMP"); dir != "" {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0o600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestAnimationOfADrawing(t *testing.T) {
	a := &Animation{}
	for frame := range 12 {
		img := image.NewNRGBA(image.Rect(0, 0, 101, 77))
		for y := 20; y < 50; y++ {
			for x := 10 + frame*4; x < 40+frame*4; x++ {
				img.SetNRGBA(x, y, color.NRGBA{250, 40, 60, 255})
			}
		}
		if _, err := a.Add(img.Pix, 101, 77, 80); err != nil {
			t.Fatal(err)
		}
		// A repeated frame only lasts longer.
		if _, err := a.Add(img.Pix, 101, 77, 20); err != nil {
			t.Fatal(err)
		}
	}
	if len(a.frames) != 12 || a.frames[3].millis != 100 {
		t.Fatal("repeated frames were kept")
	}
	out, err := a.Encode()
	if err != nil || len(out) > 4096 {
		t.Fatalf("%v, %d bytes", err, len(out))
	}
	dumpAnimation(t, "drawing.webp", out)
	for _, bad := range []struct{ size, width, height, millis int }{
		{4, 1, 1, 50}, {101 * 77 * 4, 77, 101, 50}, {101*77*4 - 1, 101, 77, 50}, {101 * 77 * 4, 101, 77, 0},
		{4 * 400 * 400, 400, 400, 50}, {0, -1, -1, 50},
	} {
		if _, err := a.Add(make([]byte, bad.size), bad.width, bad.height, bad.millis); err == nil {
			t.Fatalf("%+v accepted", bad)
		}
	}
	if _, err := (&Animation{}).Encode(); err == nil {
		t.Fatal("an empty animation was made")
	}
}

func TestAnimationIsCutAtTheLimit(t *testing.T) {
	a := &Animation{}
	more := true
	for frame := 0; more; frame++ {
		pix := make([]byte, 16*16*4)
		pix[0], pix[3] = byte(frame), 255
		var err error
		if more, err = a.Add(pix, 16, 16, 1300); err != nil {
			t.Fatal(err)
		}
	}
	if a.millis != maxStickerMillis || len(a.frames) != 4 {
		t.Fatalf("%d ms in %d frames", a.millis, len(a.frames))
	}
	if out, err := a.Encode(); err != nil || !validSticker(out) {
		t.Fatal(err)
	}
}

func TestHalfTransparentFrame(t *testing.T) {
	rng := rand.New(rand.NewPCG(3, 4))
	a := &Animation{}
	for frame := range 3 {
		img := movingPicture(64, frame, rng)
		for i := 3; i < len(img.Pix); i += 4 {
			img.Pix[i] = byte(i % 251)
		}
		if _, err := a.Add(img.Pix, 64, 64, 100); err != nil {
			t.Fatal(err)
		}
	}
	out, err := a.Encode()
	if err != nil {
		t.Fatal(err)
	}
	dumpAnimation(t, "alpha.webp", out)
}
