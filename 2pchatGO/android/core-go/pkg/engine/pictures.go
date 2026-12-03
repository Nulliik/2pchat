package engine

import (
	"bytes"
	"image"
	"image/color"
	"image/draw"
	"image/jpeg"
	"image/png"
)

// Pictures made in the application: edited photos, wallpapers and stickers.
// They arrive as PNG from memory and go into the sealed store, so no clear
// copy is ever on the disk.

const (
	maxEditedPixels = 40 << 20
	maxEditedData   = 48 << 20
)

// Formats of EncodePicture.
const (
	FormatPhoto     = "photo"
	FormatWallpaper = "wallpaper" // JPEG that fits a wallpaper frame
	FormatSticker   = "sticker"   // WebP within the sticker limits
)

// EncodePicture converts a PNG that the application drew.
func EncodePicture(data []byte, format string) ([]byte, error) {
	if len(data) > maxEditedData {
		return nil, ErrFile
	}
	cfg, err := png.DecodeConfig(bytes.NewReader(data))
	if err != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > maxEditedPixels/cfg.Height {
		return nil, ErrFile
	}
	img, err := png.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, ErrFile
	}
	switch format {
	case FormatPhoto:
		return encodeJPEG(img, 88)
	case FormatWallpaper:
		for quality := 80; quality >= 20; quality -= 20 {
			out, err := encodeJPEG(img, quality)
			if err != nil || len(out) <= wallpaperTarget {
				return out, err
			}
		}
	case FormatPreview:
		return encodePreview(cfg.Width, cfg.Height, func(quality int) ([]byte, error) {
			return encodeJPEG(img, quality)
		})
	case FormatSticker:
		if cfg.Width <= maxStickerSide && cfg.Height <= maxStickerSide {
			if out := encodeWebP(img); validSticker(out) {
				return out, nil
			}
		}
	}
	return nil, ErrFile
}

func encodeJPEG(img image.Image, quality int) ([]byte, error) {
	// JPEG has no transparency; Go would make it black.
	flat := image.NewRGBA(image.Rect(0, 0, img.Bounds().Dx(), img.Bounds().Dy()))
	draw.Draw(flat, flat.Bounds(), image.NewUniform(color.White), image.Point{}, draw.Src)
	draw.Draw(flat, flat.Bounds(), img, img.Bounds().Min, draw.Over)
	var out bytes.Buffer
	if err := jpeg.Encode(&out, flat, &jpeg.Options{Quality: quality}); err != nil {
		return nil, ErrFile
	}
	return out.Bytes(), nil
}

// PrepareData is PrepareFile for content in memory.
func (e *Engine) PrepareData(data []byte, name, id string) (string, error) {
	return e.PrepareLabeledData(data, FileLabel{Name: name}, id)
}

// PrepareLabeledData is PrepareData with a caption or an emoji.
func (e *Engine) PrepareLabeledData(data []byte, label FileLabel, id string) (string, error) {
	if e.cfg.StateDir == "" || !validID(id) || len(data) < 1 || len(data) > maxFileSize {
		return "", ErrFile
	}
	return e.sealFile(bytes.NewReader(data), int64(len(data)), label, id)
}
