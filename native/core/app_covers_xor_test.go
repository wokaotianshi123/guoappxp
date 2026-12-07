package core

import (
	"bytes"
	"testing"
)

// 一个最小的合法 JPEG 头 + 足够长的填充，用于让 nativeIsCoverImage 认出来。
func sampleCoverBytes() []byte {
	image := []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00}
	return append(image, bytes.Repeat([]byte{0x00}, 64)...)
}

func encodeSingleByteXOR(payload []byte, key byte) []byte {
	encoded := make([]byte, 0, len(payload)+1)
	encoded = append(encoded, key)
	for _, value := range payload {
		encoded = append(encoded, value^key)
	}
	return encoded
}

// 「首字节为密钥」的单字节 XOR 封面要能解出来（#325）。
func TestNativeDecodeCoverSingleByteXOR(t *testing.T) {
	image := sampleCoverBytes()
	encoded := encodeSingleByteXOR(image, 0x5A)

	decoded := nativeDecodeCover(encoded)
	if !bytes.Equal(decoded, image) {
		t.Fatalf("单字节 XOR 封面没有解对：got %d bytes, want %d bytes", len(decoded), len(image))
	}
}

// 太短的数据、或者密钥不对导致解不出图片头的，必须原样返回，不能误判。
func TestNativeDecodeCoverSingleByteXORRejectsInvalid(t *testing.T) {
	cases := []struct {
		name string
		data []byte
	}{
		{"太短", []byte{0x01, 0x02, 0x03}},
		{"不是图片", encodeSingleByteXOR(bytes.Repeat([]byte{0x11}, 200), 0x33)},
		{"空数据", nil},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			decoded := nativeDecodeCover(testCase.data)
			if !bytes.Equal(decoded, testCase.data) {
				t.Fatalf("非法数据被改写了：got %d bytes, want %d bytes", len(decoded), len(testCase.data))
			}
		})
	}
}

// 固定密钥那套必须优先于单字节 XOR：两者都能解出图片时，选固定密钥的结果。
func TestNativeDecodeCoverFixedKeysTakePrecedence(t *testing.T) {
	want := sampleCoverBytes()
	// 用固定密钥 "2019ysapp7527" 加密（只覆盖前 100 字节，和实现一致）。
	key := []byte("2019ysapp7527")
	fixed := append([]byte(nil), want...)
	for index := 0; index < min(100, len(fixed)); index++ {
		fixed[index] ^= key[index%len(key)]
	}

	decoded := nativeDecodeCover(fixed)
	if !bytes.Equal(decoded, want) {
		t.Fatal("固定密钥分支应当优先，结果不对")
	}
}
