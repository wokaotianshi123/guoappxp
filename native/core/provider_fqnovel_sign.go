package core

import (
	"crypto/md5"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"math"
	"math/bits"
	"strconv"
	"strings"
)

const (
	fqSignAppID      = "1967"
	fqSignChannelID  = "1588093228"
	fqSignSDKVersion = 67503104
)

type fqSignPair struct {
	Key   string
	Value string
}

type fqSignEntropy struct {
	EnvLaunch     uint32
	EnvPID        uint32
	NowSecs       uint32
	MessageRandom uint32
	Random        uint32
	PackedRandom  uint32
	GorgonRandom  uint32
	HeliosRandom  uint32
}

func fqSignDrawEntropy(nowMillis int64) fqSignEntropy {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return fqSignEntropy{
		EnvLaunch:     100 + uint32(binary.LittleEndian.Uint64(b[0:8])%21),
		EnvPID:        10001 + uint32(binary.LittleEndian.Uint16(b[8:10])%2000),
		NowSecs:       uint32(nowMillis / 1000),
		MessageRandom: binary.LittleEndian.Uint32(b[0:4]),
		Random:        binary.LittleEndian.Uint32(b[4:8]),
		PackedRandom:  binary.LittleEndian.Uint32(b[8:12]),
		GorgonRandom:  uint32(binary.LittleEndian.Uint16(b[12:14])),
		HeliosRandom:  binary.LittleEndian.Uint32(b[12:16]),
	}
}

func fqSignLe32(v uint32) []byte {
	out := make([]byte, 4)
	binary.LittleEndian.PutUint32(out, v)
	return out
}

func fqSignBe32(v uint32) []byte {
	out := make([]byte, 4)
	binary.BigEndian.PutUint32(out, v)
	return out
}

func fqSignRor32(v uint32, n uint32) uint32 { return bits.RotateLeft32(v, -int(n&31)) }
func fqSignRol32(v uint32, n uint32) uint32 { return bits.RotateLeft32(v, int(n&31)) }
func fqSignRor64(v uint64, n uint64) uint64 { return bits.RotateLeft64(v, -int(n&63)) }

func fqSignBitReverse(v uint8) uint8 {
	r := uint8(0)
	for i := 0; i < 8; i++ {
		r = (r << 1) | ((v >> uint(i)) & 1)
	}
	return r
}

func fqSignGetIV(iv uint32, data []byte) uint32 {
	value := iv
	for i, b := range data {
		if i&1 == 0 {
			value = (value >> 4) ^ value ^ (value << 6) ^ uint32(b)
		} else {
			inner := (value >> 7) ^ value ^ (uint32(b) | (value << 12))
			value = ^inner
		}
	}
	return value
}

func fqSignSumMD5(data []byte) uint32 {
	var padded [12]byte
	copy(padded[:], data)
	check := uint32(539100192)
	for i := 0; i < 12; i++ {
		var temp uint32
		if i&1 == 0 {
			temp = (check >> 3) ^ check
			check = uint32(padded[i]) ^ (check << 7)
		} else {
			temp = (check >> 5) ^ check
			check = ^(uint32(padded[i]) | (check << 11))
		}
		check ^= temp
	}
	return (check | 4) ^ 16777216
}

func fqSignBranchOf(querySum []byte, bodyMD5 []byte, ts []byte) uint32 {
	iv := fqSignGetIV(539167016, querySum)
	iv = fqSignGetIV(iv, bodyMD5)
	iv = fqSignGetIV(iv, ts)
	low := iv & 15
	return low - ((low*171)>>9)*3
}

func fqSignRC4Gorgon(data, key []byte) []byte {
	s := [256]uint8{}
	for i := 0; i < 256; i++ {
		s[i] = uint8(i)
	}
	j := 0
	for i := 0; i < 256; i++ {
		j = (j + int(s[i]) + int(key[i%len(key)])) & 255
		s[i] = s[j]
	}
	out := make([]byte, len(data))
	i := 0
	j = 0
	for n := 0; n < len(data); n++ {
		i = (i + 1) & 255
		x := s[i]
		j = (j + int(x)) & 255
		y := s[j]
		s[i] = y
		out[n] = data[n] ^ s[(int(y)+int(y))&255]
	}
	return out
}

func fqSignGorgon(query string, body []byte, hasBody bool, khronos, random uint32) string {
	queryMD5 := md5.Sum([]byte(query))
	var bodyMD5 [16]byte
	if hasBody {
		bodyMD5 = md5.Sum(body)
	}
	input := make([]byte, 0, 20)
	input = append(input, queryMD5[0], queryMD5[1], queryMD5[2], queryMD5[3])
	input = append(input, bodyMD5[0], bodyMD5[1], bodyMD5[2], bodyMD5[3])
	input = append(input, 0, 0, 0, 0)
	input = append(input, fqSignLe32(fqSignSDKVersion)...)
	input = append(input, fqSignBe32(khronos)...)
	key := []byte{74, 64, 22, uint8((random >> 8) & 255), 71, 108, 1, uint8(random & 255)}
	out := fqSignRC4Gorgon(input, key)
	n := len(out)
	for i := 0; i < n; i++ {
		value := out[i]
		swapped := (value >> 4) | (value << 4)
		next := out[0]
		if i+1 < n {
			next = out[i+1]
		}
		out[i] = ^(fqSignBitReverse(next^swapped) ^ 20)
	}
	result := append([]byte{132, 4, uint8(random & 255), uint8((random >> 8) & 255), 64, 1}, out...)
	return hex.EncodeToString(result)
}

func fqSignDiffuse(words []uint64) []uint64 {
	table := []uint64{words[0]}
	b0, b8 := words[0], words[1]
	queue := append([]uint64(nil), words[2:]...)
	for i := uint64(0); i < 34; i++ {
		x8 := (fqSignRor64(b8, 8) + b0) ^ i
		queue = append(queue, x8)
		x8 ^= fqSignRor64(b0, 61)
		table = append(table, x8)
		b0 = x8
		b8 = queue[0]
		queue = queue[1:]
	}
	return table
}

func fqSignHelios(khronos, random uint32) string {
	seed := append(fqSignLe32(random), []byte(fqSignAppID)...)
	digest := md5.Sum(seed)
	ascii := []byte(hex.EncodeToString(digest[:]))
	words := make([]uint64, 4)
	for i := 0; i < 4; i++ {
		words[i] = binary.LittleEndian.Uint64(ascii[i*8 : i*8+8])
	}
	table := fqSignDiffuse(words)
	text := strconv.FormatUint(uint64(khronos), 10) + "-" + fqSignChannelID + "-" + fqSignAppID
	fill := byte(16 - len(text)%16)
	size := (len(text) + 1 + 15) / 16 * 16
	padded := make([]byte, size)
	for i := range padded {
		padded[i] = fill
	}
	copy(padded, text)
	out := append([]byte(nil), fqSignLe32(random)...)
	for off := 0; off < len(padded); off += 16 {
		a := binary.LittleEndian.Uint64(padded[off : off+8])
		b := binary.LittleEndian.Uint64(padded[off+8 : off+16])
		for _, t := range table[:34] {
			b = t ^ (a + fqSignRor64(b, 8))
			a = b ^ fqSignRor64(a, 61)
		}
		var ab [16]byte
		binary.LittleEndian.PutUint64(ab[0:8], a)
		binary.LittleEndian.PutUint64(ab[8:16], b)
		out = append(out, ab[:]...)
	}
	return base64.StdEncoding.EncodeToString(out)
}

const fqSignSboxB64 = "+n0Ia5xZs0sEXznQOEqRmQBnpiCf9U2Ccybu3xhmgzOAAxn72f6uqqmwUsYL83klTni0NqxdGieeiNu9PGPsSRXBMB/cuFbUbM3KCUPINaPvHvSW0vwOcnuUhNHqRVpiAj/TEoE0K91+5ijypUYTATsh9mE3KSoN7Yyvv51cuyR2D3XkU4nhmI2xmmVwT1RMWKtub4sjxAcRDLrPoKSO2AU9FLLadMPX577Wf95IFj6FkKFVt3dCIsmGUC4X+WQxLJvxbRxEaOPpqJOXyzJX6+Vxaq3AzMfF/WAdoi1Hp+JRaV56zgpBtpWP97mH4DoGEIq1+FvV8LyS/3wvwugbQOwb2r26mJEMsiuDQTRn+wrYdrVGBVlhI3WQhyrjUBVMrLF5667llUcEaPCGPVGLD8qO5LlO8hKCvA7V9+8oJc9bXelqVQLhM76T5/WtnT45JKji+hdX0HoNCDDWuKON/QeaxB5uImSX0h2wv0VmP2zd2yeApxHcpsVS+MC2yFwAc2B7oBkTqsk1SEvTpM2fmfMQREBUfin0Bh+iq6EvPPavhWI2IX9e3yAas7Tm/3KEj2UmlFp36kN4x0rMLBRrxuh0U/zUHM4xcAMYjJY4MonxOl/X+alpt2M3WMI7w3HLnpIBigtNiJu7T21v4P6lSd5WFgntnMEt7oF92XzRLkJbTcGmXepE/UVOG6E/0YnhfS+q26utWcuxzpooyeD2cDlK1/8w9d28VzsRjbLuALbmGlp8+d7EzS6Au7lMpZ+ECMZvQmzwJ+eLOpxR+2chdUExp8ogQyq3v9l68rX4jCwjg0+PYKAEEzcU4wHFY2ZcdIHfWL1okD3SszT0GZMyKdZJrg1L2AeerB4tC0C4crp2EHGo5FYdSP7lwkeR2ocmnR+Ia8CYviUJlzOjhRZef9xuVOn3qcjow3fQgivsAmKKkg4+sA8F8/GWeDiGNhg8JM8KtFPMYWWkx5TVFX5t73kiNRJqjlIGVXtGZFCV4gzt0xcDopuZ6xz8r9Rzafpf9ywev8jh8592gHFIqpStZPuJxmDDMrNN0uBE3V+oscdoIzTJbRJ/t+sVvqnReJOgDJKk10fjisJwqyZBmnmn2BSFj8BvVtCMEbkuPOKdzw7eA11GPs04Qw8zWtkaZWwiO/wwpojqN6K0jY5RnNZA7vn4hPSul+nKCkVnVwQvg1zVxcSCtqORmB9KrJaBbssbCQivGJVJfVTt+hYxOtq4ZvWl8f4QAQZ0zGPffCgl9s6yT4vlvIdpu4YhBwA25wtQWZsc6GJYGWHyvSdeuh3mmUI9DSq13Fsp8C1MU3tqc04/df9LoTUXVXI5INOw/e8C7Hd+5CvbkMEFnnrUUmskEw=="
const fqSignBranch2OrdersHex = "0f0704000908030a060b050d0e010c020f05080c0009020103070e060b0a0d04060500070c000a04080f010b0d09020e060b02050403080101070a000d0c090e0d070e0f0b0208030c0509010004060a0d0902060f0b0a040807000c0503010e0c090f07060f030e020d0405010b0a000c050a090e0802040407030f01060b000b0f0408020a0700090d06010e03050c0b060a0508020c03070f0e090d0001040906080f050800040a0b030d01020c0e090d0c0604070a03030f00080105020e01000d0f090a0b0e0402080703060c0501080a0c0f0905060b000304020e070d04080f000c0f0e0d0a01060207090503040205080d0b0a0606000e0f070c09030a08040f000b01060d0c0709030e05020a070b050f00020e0108030d0c0609040d070f08050f06040b0a0e0c090002030d0c020704010b0e0e08060f09050003"

var fqSignBranch2SV = [...]uint32{2813263392, 1900671446, 1206176263, 3920990055, 2478384350, 3323252981, 951050479, 2998644083, 3796124867, 2637884571, 3749394404, 3635506496, 4172034488, 1991878923, 836252654, 2503986788, 892704164, 1175044411, 915558408, 2355956005, 1576386935, 486274347, 2320476144, 290235230, 2173958532, 2054850355, 829076693, 1008783305, 2799191123, 974671884, 2039399546, 2544331560, 1724186518, 1366385731, 231930939, 3043585447, 3152755397, 1548997124, 3542485198, 1920580076, 4095250127, 4158100443, 858571921, 2876681749, 2615928615, 413143940, 1542060199, 1603315540, 968254400, 912735363, 2090005780, 2642253015, 3806910890, 1602133673, 2059224401, 1453196762, 1084380722, 1039509925, 3132325248, 1161987804, 1063079544, 64468829, 2986232567, 2779457187}
var fqSignBranch0IV = [...]uint32{3299313024, 3015769401, 3314308742, 3383376807, 4121406962, 2520526545}
var fqSignBranch0TT = [...]uint32{3954593711, 128638146, 3476129727, 3759225087, 1829502207, 1513137086, 3021657656, 873991864, 4063488879, 2980414668, 3435335111, 1204935505, 3579204574, 1890078625, 1464286226, 4151247496, 738688778, 3658336976, 4223168364, 4257533696, 1753874957, 3866543782, 2362848139, 440175886, 3437801579, 1792077067, 2689738519, 3698437251, 579197809, 3585400230, 1936688720, 1700802668, 1635574438, 3827515774, 172024131, 1414414386, 2296380202, 1902910176, 1279687304, 95566771, 3788552294, 3131301048, 2922607827, 3275233872, 386070363, 4268598120, 4038381384, 1309670328, 1923797261, 650459709, 4072464630, 3025499521, 1243971549, 2352054946, 2869640070, 1029569300, 1326462516, 3548074711, 1146027798, 3943314385, 1822977902, 2640807, 137919738, 1605596550}
var fqSignBranch0Init = [...]uint32{2059030472, 1729520903, 1677982208, 873419055, 984304912, 3005047866, 2874125293, 2152413264}
var fqSignBranch0Rounds = [6][11]uint32{
	{101, 5, 7, 6, 3, 2, 1, 0, 5, 4, 3},
	{96, 0, 6, 7, 5, 3, 2, 1, 5, 4, 4},
	{96, 7, 6, 2, 1, 4, 0, 5, 4, 3, 5},
	{99, 3, 6, 2, 4, 5, 1, 0, 0, 7, 6},
	{96, 0, 5, 6, 7, 3, 1, 2, 5, 4, 4},
	{100, 2, 0, 3, 5, 4, 6, 7, 2, 1, 5},
}

var fqSignAESCon2 = [4][4]int{{1, 0, 2, 3}, {2, 0, 3, 1}, {0, 1, 3, 2}, {1, 0, 2, 3}}
var fqSignAESOrder = [4][16]int{
	{0, 9, 14, 11, 4, 13, 2, 7, 8, 1, 6, 15, 12, 5, 10, 3},
	{0, 9, 14, 15, 4, 13, 2, 7, 8, 1, 6, 3, 12, 5, 10, 11},
	{0, 9, 14, 7, 4, 13, 2, 11, 8, 1, 6, 3, 12, 5, 10, 15},
	{0, 9, 14, 11, 4, 13, 2, 7, 8, 1, 6, 15, 12, 5, 10, 3},
}
var fqSignAESInitWord = [4]uint32{3389152732, 2185086278, 3376547203, 3264750175}

type fqSignAESV3 struct {
	box   []byte
	con2  [4]int
	order [16]int
	keys  [12][4]byte
}

func fqSignSbox() []byte {
	raw, _ := base64.StdEncoding.DecodeString(fqSignSboxB64)
	return raw
}

func fqSignBranch2Orders() []byte {
	raw, _ := hex.DecodeString(fqSignBranch2OrdersHex)
	return raw
}

func fqSignExpandAES(key []byte, word int, box []byte) [12][4]byte {
	init := fqSignAESInitWord[word]
	var initial [16]byte
	for i := 0; i < 4; i++ {
		copy(initial[i*4:i*4+4], fqSignLe32(init))
	}
	var expanded [48]byte
	for i := 0; i < 16; i++ {
		expanded[i] = initial[i] ^ key[i]
	}
	rounds := uint32(8)
	for i := 4; i < 12; i++ {
		at := 4 * (i - 1)
		a, b, c, d := expanded[at], expanded[at+1], expanded[at+2], expanded[at+3]
		if i&3 == 0 {
			t := uint8(((init >> (rounds & 24)) ^ uint32(box[b])) & 255)
			b = box[c]
			c = box[d]
			d = box[a]
			a = t
		}
		rounds = (rounds + 2) & 0xffffffff
		expanded[at+4] = a ^ expanded[at-12]
		expanded[at+5] = b ^ expanded[at-11]
		expanded[at+6] = c ^ expanded[at-10]
		expanded[at+7] = d ^ expanded[at-9]
	}
	var keys [12][4]byte
	for i := 0; i < 12; i++ {
		keys[i] = [4]byte{expanded[i*4], expanded[i*4+1], expanded[i*4+2], expanded[i*4+3]}
	}
	return keys
}

func fqSignNewAESV3(khronos uint32) fqSignAESV3 {
	all := fqSignSbox()
	word := int(khronos & 3)
	keyHex, _ := hex.DecodeString("f1593376766ea98d34f31b057a9d5be4")
	return fqSignAESV3{
		box:   all[word*256 : word*256+256],
		con2:  fqSignAESCon2[word],
		order: fqSignAESOrder[word],
		keys:  fqSignExpandAES(keyHex, word, all[word*256:word*256+256]),
	}
}

func fqSignAESBlock(a *fqSignAESV3, value []byte) []byte {
	var state [4][4]uint8
	for i := 0; i < 4; i++ {
		for j := 0; j < 4; j++ {
			state[i][j] = value[i*4+j]
		}
	}
	addCon := func(start int) {
		for i := 0; i < 4; i++ {
			for j := 0; j < 4; j++ {
				state[i][j] ^= a.keys[start+i][a.con2[j]]
			}
		}
	}
	addCon(0)
	for i := 1; i < 3; i++ {
		for r := 0; r < 4; r++ {
			for c := 0; c < 4; c++ {
				state[r][c] = a.box[state[r][c]]
			}
		}
		oldSub := state
		for r := 0; r < 4; r++ {
			state[r] = oldSub[a.con2[r]]
		}
		var flat [16]uint8
		for r := 0; r < 4; r++ {
			for c := 0; c < 4; c++ {
				flat[r*4+c] = state[r][c]
			}
		}
		for idx := 0; idx < 16; idx++ {
			state[idx/4][idx%4] = flat[a.order[idx]]
		}
		if i == 1 {
			oldShift := state
			for r := 0; r < 4; r++ {
				for c := 0; c < 4; c++ {
					state[r][c] = oldShift[r][a.con2[c]]
				}
			}
			xt := func(x uint8) uint8 {
				v := x << 1
				if x&128 != 0 {
					v ^= 27
				}
				return v
			}
			for c := 0; c < 4; c++ {
				t := state[0][c] ^ state[1][c] ^ state[2][c] ^ state[3][c]
				u := state[0][c]
				state[0][c] ^= t ^ xt(state[0][c]^state[1][c])
				state[1][c] ^= t ^ xt(state[1][c]^state[2][c])
				state[2][c] ^= t ^ xt(state[2][c]^state[3][c])
				state[3][c] ^= t ^ xt(state[3][c]^u)
			}
		}
		addCon(i * 4)
	}
	for r := 0; r < 4; r++ {
		for c := 0; c < 4; c++ {
			state[r][c] ^= a.keys[4+r][c]
		}
	}
	out := make([]byte, 16)
	for i := 0; i < 4; i++ {
		for j := 0; j < 4; j++ {
			out[i*4+j] = state[i][j]
		}
	}
	return out
}

func fqSignAESEncrypt(data, iv []byte, khronos uint32) []byte {
	source := append([]byte(nil), data...)
	byteAt := func(i int) byte {
		if i < 0 || i >= len(source) {
			return 0
		}
		return source[i]
	}
	plaintext := make([]byte, 32)
	for i := 0; i < 31; i++ {
		at := i * 8
		n0 := (byteAt(at) >> 4) & 2
		n1 := n0 | (byteAt(at+1) & 64)
		n2 := n1 | ((byteAt(at+2) >> 2) & 1)
		n3 := n2 | ((byteAt(at+3) << 3) & 255 & 128)
		n4 := n3 | ((byteAt(at+4) >> 1) & 4)
		n5 := n4 | ((byteAt(at+5) << 3) & 255 & 16)
		n6 := n5 | ((byteAt(at+6) << 5) & 255 & 32)
		plaintext[i] = n6 | ((byteAt(at+7) >> 4) & 8)
	}
	plaintext[31] = 1
	aesV3 := fqSignNewAESV3(khronos)
	previous := append([]byte(nil), iv...)
	blockBytes := make([]byte, 0, 32)
	for off := 0; off < 32; off += 16 {
		xored := make([]byte, 16)
		for i := 0; i < 16; i++ {
			xored[i] = plaintext[off+i] ^ previous[i%len(previous)]
		}
		value := fqSignAESBlock(&aesV3, xored)
		blockBytes = append(blockBytes, value...)
		previous = value
	}
	out := source
	for i := 0; i < 31; i++ {
		at := i * 8
		k := uint32(blockBytes[i])
		out[at] = byte(uint32(out[at])&223 | (k<<4)&32)
		out[at+1] = byte(uint32(out[at+1])&191 | k&64)
		out[at+2] = byte(uint32(out[at+2])&251 | (k<<2)&4)
		out[at+3] = byte(uint32(out[at+3])&239 | (k>>3)&16)
		out[at+4] = byte(uint32(out[at+4])&247 | (k+k)&255&8)
		out[at+5] = byte(uint32(out[at+5])&253 | (k>>3)&2)
		out[at+6] = byte(uint32(out[at+6])&254 | (k>>5)&1)
		out[at+7] = byte(uint32(out[at+7])&127 | (k<<4)&128)
	}
	return append([]byte{blockBytes[31]}, out...)
}

func fqSignExpandWords(data []byte) []uint32 {
	di := make([]uint32, 0, 128)
	for off := 0; off+4 <= len(data); off += 4 {
		di = append(di, binary.BigEndian.Uint32(data[off:off+4]))
	}
	if len(di) < 16 {
		pad := make([]uint32, 16-len(di))
		di = append(di, pad...)
	}
	di0 := di[0]
	for i := 0; i < 112; i++ {
		di1 := di[i+1]
		di14 := di[i+14]
		r1 := fqSignRol32(di1, 14) ^ fqSignRol32(di1, 25) ^ (di1 >> 3)
		r2 := fqSignRol32(di14, 13) ^ fqSignRol32(di14, 15) ^ (di14 >> 10)
		di = append(di, di0+di[i+9]+r1+r2)
		di0 = di1
	}
	return di
}

func fqSignMixRounds(stateIn []uint32, rounds [11]uint32, di, tt []uint32, ivV1 uint32) []uint32 {
	state := append([]uint32(nil), stateIn...)
	for i := uint32(0); i < rounds[0]; i++ {
		base := (ivV1 + i) & 0xffffffff
		w := di[base&127]
		n1 := ((state[rounds[3]] ^ state[rounds[4]]) & state[rounds[1]]) ^ state[rounds[3]]
		n2 := fqSignRol32(state[rounds[1]], 26) ^ fqSignRol32(state[rounds[1]], 21) ^ fqSignRol32(state[rounds[1]], 7)
		n4 := w + n1 + n2 + tt[base&63] + state[rounds[5]]
		n5 := fqSignRol32(state[rounds[2]], 30) ^ fqSignRol32(state[rounds[2]], 19) ^ fqSignRol32(state[rounds[2]], 10)
		n6 := (state[rounds[2]] & state[rounds[6]]) | ((state[rounds[2]] | state[rounds[6]]) & state[rounds[7]])
		n7 := n5 + n6
		old := state[rounds[9]]
		last := state[len(state)-1]
		next := make([]uint32, len(state))
		next[0] = last
		copy(next[1:], state[:len(state)-1])
		next[rounds[10]] = n7 + n4
		next[rounds[8]] = old + n4
		state = next
	}
	return state
}

func fqSignBranch0F13(querySM3, bodyMD5, ts []byte, khronos uint32, ivV0 uint32) []byte {
	idx := ivV0
	if idx >= uint32(len(fqSignBranch0IV)) {
		idx = uint32(len(fqSignBranch0IV)) - 1
	}
	ivV1 := fqSignBranch0IV[idx]
	countV1 := (ivV1 + khronos + 1) & 255
	countV2 := (ivV1 + khronos) & 0xffffffff
	tt := make([]uint32, len(fqSignBranch0TT))
	for i, v := range fqSignBranch0TT {
		tt[i] = fqSignRor32(v, countV1)
	}
	n0 := (countV2 + 2) & 7
	seed := [4]uint32{250, 69, 97, 215}
	pad := make([]byte, len(seed))
	for i := range seed {
		combined := seed[i] | (seed[i] << 8)
		pad[i] = byte((combined >> n0) & 255)
	}
	data := make([]byte, 0, 64)
	data = append(data, querySM3...)
	data = append(data, bodyMD5...)
	data = append(data, ts...)
	data = append(data, pad...)
	tailHex, _ := hex.DecodeString("00000000000001a0")
	data = append(data, tailHex...)
	di := fqSignExpandWords(data)
	init := make([]uint32, len(fqSignBranch0Init))
	for i, v := range fqSignBranch0Init {
		init[i] = fqSignRor32(v, countV2&31)
	}
	d := fqSignMixRounds(init, fqSignBranch0Rounds[idx], di, tt, ivV1)
	ret := make([]byte, 32)
	for i := 0; i < 8; i++ {
		binary.BigEndian.PutUint32(ret[i*4:], d[i]+init[i])
	}
	for i := 0; i < 16; i++ {
		ret[i] ^= ret[16+i]
	}
	out := append([]byte(nil), ret[:16]...)
	return append(out, fqSignLe32(fqSignSumMD5(ret[:16]))...)
}

func fqSignMD5V3Step(kind int, a, b, c, d, m, shift2, constant uint32) uint32 {
	var f uint32
	switch kind {
	case 0:
		f = (b & c) | (^b & d)
	case 1:
		f = (b & d) | (c & ^d)
	case 2:
		f = b ^ c ^ d
	default:
		f = c ^ (b | ^d)
	}
	return b + fqSignRol32(a+f+m+constant, shift2)
}

func fqSignMD5SumV3(message []byte, countV2 uint32, orders []byte, countV1 uint32) []byte {
	sv := make([]uint32, len(fqSignBranch2SV))
	for i, v := range fqSignBranch2SV {
		sv[i] = fqSignRor32(v, countV1)
	}
	start := [4]uint32{
		fqSignRor32(2044785403, countV2),
		fqSignRor32(3367314800, countV2),
		fqSignRor32(3955423437, countV2),
		fqSignRor32(2081443219, countV2),
	}
	endCount := (countV2 + 6) & 255
	end := [4]uint32{
		fqSignRor32(431900774, endCount),
		fqSignRor32(3898181300, endCount),
		fqSignRor32(3785044590, endCount),
		fqSignRor32(1909577684, endCount),
	}
	var m [16]uint32
	for i := 0; i < 16 && i*4+4 <= len(message); i++ {
		m[i] = binary.LittleEndian.Uint32(message[i*4 : i*4+4])
	}
	orderAt := func(i int) byte {
		if i < 0 || i >= len(orders) {
			return 0
		}
		return orders[i]
	}
	a, b, c, d := start[0], start[1], start[2], start[3]
	run := func(kind int, shifts [16]uint32, offset int) {
		for i := 0; i < 16; i++ {
			phase := i & 3
			w := m[orderAt(offset+i)]
			k := sv[offset+i]
			switch phase {
			case 0:
				a = fqSignMD5V3Step(kind, a, b, c, d, w, shifts[i], k)
			case 1:
				d = fqSignMD5V3Step(kind, d, a, b, c, w, shifts[i], k)
			case 2:
				c = fqSignMD5V3Step(kind, c, d, a, b, w, shifts[i], k)
			default:
				b = fqSignMD5V3Step(kind, b, c, d, a, w, shifts[i], k)
			}
		}
	}
	run(0, [16]uint32{7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22}, 0)
	run(1, [16]uint32{5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20}, 16)
	run(2, [16]uint32{4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23}, 32)
	run(3, [16]uint32{6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21}, 48)
	words := make([]byte, 0, 16)
	words = append(words, fqSignLe32(((start[0]+a)^end[0])&0xffffffff)...)
	words = append(words, fqSignLe32(((start[1]+b)^end[1])&0xffffffff)...)
	words = append(words, fqSignLe32(((start[2]+c)^end[2])&0xffffffff)...)
	words = append(words, fqSignLe32(((start[3]+d)^end[3])&0xffffffff)...)
	return append(words, fqSignLe32(fqSignSumMD5(words))...)
}

func fqSignBranch2F13(iv uint32, querySM3, bodyMD5, ts []byte, khronos uint32) []byte {
	v := (iv & 13) * 86
	ivV0 := ((v >> 15) & 255) + ((v >> 8) & 255)
	n1s := [5]uint32{2306929307, 3948190847, 2961647323, 3557602790, 3908393444}
	n1Idx := ivV0
	if n1Idx >= uint32(len(n1s)) {
		n1Idx = uint32(len(n1s)) - 1
	}
	n1 := n1s[n1Idx]
	countV1 := (n1 + khronos + 1) & 255
	countV2 := (n1 + khronos) & 0xffffffff
	shift2 := (countV2 + 5) & 7
	seed := [8]uint32{132, 150, 119, 157, 212, 21, 11, 248}
	pad := make([]byte, len(seed))
	for i := range seed {
		combined := seed[i] | (seed[i] << 8)
		pad[i] = byte((combined >> shift2) & 255)
	}
	input := make([]byte, 0, 64)
	input = append(input, querySM3...)
	input = append(input, bodyMD5...)
	input = append(input, ts...)
	input = append(input, pad...)
	tailHex, _ := hex.DecodeString("a0010000")
	input = append(input, tailHex...)
	all := fqSignBranch2Orders()
	begin := int(ivV0 << 6)
	orders := make([]byte, 64)
	if begin >= 0 && begin < len(all) {
		copy(orders, all[begin:min(begin+64, len(all))])
	}
	return fqSignMD5SumV3(input, countV2, orders, countV1)
}

func fqSignHashF13(querySM3, bodyMD5, ts []byte, khronos uint32) []byte {
	iv := fqSignGetIV(539167016, querySM3)
	iv = fqSignGetIV(iv, bodyMD5)
	iv = fqSignGetIV(iv, ts)
	low := iv & 15
	ivV0 := (low * 171) >> 9
	branch := low - ivV0*3
	if branch == 2 {
		return fqSignBranch2F13(iv, querySM3, bodyMD5, ts, khronos)
	}
	if branch != 0 {
		summed := append(append([]byte(nil), querySM3...), bodyMD5...)
		out := append([]byte(nil), querySM3[:16]...)
		out = append(out, bodyMD5...)
		return append(out, fqSignLe32(fqSignSumMD5(summed))...)
	}
	return fqSignBranch0F13(querySM3, bodyMD5, ts, khronos, ivV0)
}

func fqSignVarint(value uint64) []byte {
	out := make([]byte, 0, 10)
	v := value
	for v > 127 {
		out = append(out, byte(v&127|128))
		v >>= 7
	}
	return append(out, byte(v))
}

func fqSignProtoKey(tag, wire uint64) []byte {
	return fqSignVarint(tag<<3 | wire)
}

func fqSignProtoBytes(tag uint64, body []byte) []byte {
	if len(body) == 0 {
		return nil
	}
	out := fqSignProtoKey(tag, 2)
	out = append(out, fqSignVarint(uint64(len(body)))...)
	return append(out, body...)
}

func fqSignProtoString(tag uint64, s string) []byte {
	return fqSignProtoBytes(tag, []byte(s))
}

func fqSignProtoSInt(tag uint64, value int64) []byte {
	zigzag := uint64(value<<1) ^ uint64(value>>63)
	out := fqSignProtoKey(tag, 0)
	return append(out, fqSignVarint(zigzag)...)
}

func fqSignProtoFloat(tag uint64, value float32) []byte {
	bits := make([]byte, 4)
	binary.LittleEndian.PutUint32(bits, math.Float32bits(value))
	out := fqSignProtoKey(tag, 5)
	return append(out, bits...)
}

func fqSignSM3(input []byte) []byte {
	sum := hongguoSM3(input)
	return sum[:]
}

func fqSignXmxor(data, key []byte) []byte {
	n := len(data)
	if n == 0 {
		return []byte{}
	}
	encoded := make([]byte, n)
	for i := 0; i < n; i++ {
		at := (i * 4) & 28
		d0, d1 := key[at], key[at+1]
		d2 := byte(((uint32(data[i])<<4 | uint32(data[i])>>4) & 255) + uint32(d0))
		d2 = (^d2) ^ d1
		d2 = (d2 << 3) | (d2 >> 5)
		d2 = d2 + d1
		d2 ^= d0
		encoded[n-i-1] = ^d2
	}
	last := encoded[n-1] ^ encoded[n-2]
	first := encoded[0]
	encoded[0] = byte((int(^uint8(last)) + int(first)) & 255)
	encoded[1] = byte((((uint32(encoded[0]) ^ uint32(encoded[n-1]) ^ 254) + uint32(encoded[1])) & 255))
	shifted := (encoded[1] << 3) | (encoded[1] >> 5)
	fix2 := byte((int32(last) - int32(first)) ^ int32(shifted^2))
	encoded[2] = encoded[2] + fix2
	for i := 0; i < n-4; i++ {
		sh := (encoded[i+2] << 3) | (encoded[i+2] >> 5)
		temp := byte(uint32(sh) ^ uint32(encoded[i+1]) ^ uint32((i+3)&255))
		encoded[i+3] = byte((int(^uint8(temp)) + int(encoded[i+3])) & 255)
	}
	encoded[n-1] ^= encoded[n-2]
	sum := uint32(0)
	for i := 1; i < n; i++ {
		sum += uint32(encoded[i])
	}
	encoded[0] = byte(((uint32(encoded[0]) ^ uint32(encoded[1])) + (sum & 255)) & 255)
	return encoded
}

func fqSignKeyHash(signKey []byte, random uint32) ([]byte, []byte) {
	r := random
	seedInput := append(append(append([]byte(nil), signKey...), fqSignLe32(r)...), signKey...)
	hash := fqSignSM3(seedInput)
	d1 := (r >> 16) & 255
	d2 := (d1 << 11) | (r >> 24)
	d2 ^= d1 >> 5
	d2 ^= d1
	d2 = ^d2
	return hash, fqSignLe32(d2)
}

func fqSignDeviceProto(deviceID string) []byte {
	var b []byte
	add := func(part []byte) { b = append(b, part...) }
	add(fqSignProtoSInt(1, 1))
	add(fqSignProtoSInt(2, 2))
	add(fqSignProtoString(3, fqSignAppID))
	add(fqSignProtoString(4, deviceID))
	add(fqSignProtoString(5, "Ai6svO3PyrwDOUSmO6ZcResxu"))
	add(fqSignProtoString(6, "!noperm!"))
	add(fqSignProtoSInt(7, -888888))
	add(fqSignProtoSInt(8, -888888))
	add(fqSignProtoSInt(9, 3))
	add(fqSignProtoSInt(10, -888888))
	add(fqSignProtoString(11, "!notset!"))
	add(fqSignProtoString(12, "Asia/Shanghai,8"))
	add(fqSignProtoString(13, "zh_CN"))
	add(fqSignProtoSInt(14, 4))
	add(fqSignProtoFloat(16, 255.24993896484375))
	add(fqSignProtoFloat(17, 35.58599090576172))
	add(fqSignProtoFloat(18, 3.467449188232422))
	add(fqSignProtoFloat(19, 3.467449188232422))
	add(fqSignProtoFloat(20, 255.1754913330078))
	add(fqSignProtoFloat(21, 42.17544174194336))
	add(fqSignProtoString(22, "16"))
	add(fqSignProtoSInt(23, 41))
	add(fqSignProtoSInt(24, 36))
	add(fqSignProtoSInt(25, 1728388016635))
	add(fqSignProtoSInt(26, 1728388016635))
	add(fqSignProtoSInt(27, 1728388016635))
	add(fqSignProtoSInt(28, 1728388016637))
	add(fqSignProtoSInt(29, -1))
	add(fqSignProtoString(30, "25053RT47C"))
	add(fqSignProtoString(31, "Redmi"))
	add(fqSignProtoString(32, "25053RT47C"))
	add(fqSignProtoString(33, "25053RT47C"))
	add(fqSignProtoString(34, "Xiaomi"))
	add(fqSignProtoString(35, "Redmi"))
	add(fqSignProtoString(36, "Redmi"))
	add(fqSignProtoSInt(38, 31))
	return b
}

func fqSignMedusa(rawURL string, body []byte, hasBody bool, khronos uint32, deviceID, versionName string, entropy fqSignEntropy) string {
	var bodyMD5 [16]byte
	if hasBody {
		bodyMD5 = md5.Sum(body)
	}
	queryRaw := ""
	if q := strings.IndexByte(rawURL, '?'); q >= 0 {
		queryRaw = rawURL[q+1:]
	}
	querySM3 := fqSignSM3([]byte(queryRaw))
	ts := fqSignLe32(khronos)
	queryBodyTS := fqSignHashF13(querySM3, bodyMD5[:], ts, khronos)
	check := ((uint32(querySM3[0]&63) << 14) | 402653185 | (uint32(queryBodyTS[0]&63) << 8)) & 0xffffffff
	var nested []byte
	nested = append(nested, fqSignProtoSInt(1, 111)...)
	nested = append(nested, fqSignProtoSInt(2, 10)...)
	nested = append(nested, fqSignProtoSInt(3, 694367)...)
	nested = append(nested, fqSignProtoSInt(5, 586952199)...)
	var nested13 []byte
	nested13 = append(nested13, fqSignProtoSInt(1, int64(entropy.NowSecs))...)
	nested13 = append(nested13, fqSignProtoSInt(2, -2)...)
	nested13 = append(nested13, fqSignProtoSInt(4, 200)...)
	var env []byte
	env = append(env, fqSignProtoSInt(1, int64(entropy.EnvLaunch))...)
	env = append(env, fqSignProtoSInt(2, 146331399)...)
	env = append(env, fqSignProtoSInt(3, 146331396)...)
	env = append(env, fqSignProtoSInt(5, 7)...)
	env = append(env, fqSignProtoString(6, "v04.06.04.03-bugfix")...)
	env = append(env, fqSignProtoSInt(7, int64(entropy.EnvPID))...)
	env = append(env, fqSignProtoBytes(12, fqSignDeviceProto(deviceID))...)
	env = append(env, fqSignProtoBytes(13, nested13)...)
	env = append(env, fqSignProtoString(14, versionName)...)
	queryHashInput := append(append(append([]byte(nil), []byte(queryRaw)...), bodyMD5[:]...), []byte("none")...)
	queryHash := fqSignSM3(queryHashInput)
	fixed1, _ := hex.DecodeString("f7e85ffad7d7dc3bd62ac87057cf6118")
	fixed2, _ := hex.DecodeString("4001000000000000")
	var message []byte
	put := func(p []byte) { message = append(message, p...) }
	put(fqSignProtoBytes(1, fixed1))
	put(fqSignProtoSInt(2, 3))
	put(fqSignProtoSInt(3, int64(entropy.MessageRandom)))
	put(fqSignProtoString(4, fqSignAppID))
	put(fqSignProtoString(5, deviceID))
	put(fqSignProtoString(6, fqSignChannelID))
	put(fqSignProtoString(7, versionName))
	put(fqSignProtoString(8, "v04.06.04-ml-android"))
	put(fqSignProtoSInt(9, fqSignSDKVersion))
	put(fqSignProtoBytes(10, fixed2))
	put(fqSignProtoSInt(12, int64(khronos)))
	put(fqSignProtoBytes(13, queryBodyTS))
	put(fqSignProtoBytes(14, querySM3[:6]))
	put(fqSignProtoBytes(15, nested))
	put(fqSignProtoString(16, "AXYQOS6n2m60x1fVZHIrH3iol"))
	put(fqSignProtoSInt(17, int64(khronos)))
	put(fqSignProtoBytes(19, queryHash))
	put(fqSignProtoString(20, "none"))
	put(fqSignProtoSInt(21, 312))
	put(fqSignProtoBytes(23, env))
	put(fqSignProtoString(24, `{"cmr":16777216,"cmr2":16777216,"un_h":1879194040,"vpn":0,"kd":0,"fkd":3672518972,"pd":-1872573247,"dyn":"","do":0,"tk":true}`))
	medusaSignKey, _ := hex.DecodeString("8ebdfa3806ecc5cee79423e6029ed82540bc2218bb7eaef71cb691f7aa8aa2f5")
	hash, seed := fqSignKeyHash(medusaSignKey, entropy.Random)
	transformed := append(append([]byte(nil), fixed2...), fqSignXmxor(message, hash)...)
	for i, j := 0, len(transformed)-1; i < j; i, j = i+1, j-1 {
		transformed[i], transformed[j] = transformed[j], transformed[i]
	}
	for i := 0; i < len(transformed); i++ {
		transformed[i] ^= seed[(^i)&3]
	}
	packed := []byte{53}
	packed = append(packed, fqSignLe32(entropy.PackedRandom)...)
	packed = append(packed, fqSignLe32(check)...)
	packed = append(packed, transformed...)
	packed = append(packed, byte(entropy.Random>>16), byte(entropy.Random>>24))
	medusaAESIV, _ := hex.DecodeString("1fe109a4125283f418de9e051a969e12")
	encrypted := fqSignAESEncrypt(packed, medusaAESIV, khronos)
	version, _ := hex.DecodeString("03000000f7e85ffad7d7dc3bd62ac87057cf6118")
	prefix := make([]byte, 20)
	for i := 0; i < 5; i++ {
		v := binary.LittleEndian.Uint32(version[i*4 : i*4+4])
		binary.LittleEndian.PutUint32(prefix[i*4:i*4+4], v^khronos)
	}
	out := append([]byte(nil), prefix...)
	out = append(out, byte(entropy.Random&255), byte((entropy.Random>>8)&255), 0, 1)
	out = append(out, encrypted...)
	return base64.StdEncoding.EncodeToString(out)
}

func fqSignEncodeComponent(value string) string {
	const unreserved = "-_.!~*'()"
	hexChars := "0123456789ABCDEF"
	var b strings.Builder
	for i := 0; i < len(value); i++ {
		c := value[i]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || strings.IndexByte(unreserved, c) >= 0 {
			b.WriteByte(c)
		} else {
			b.WriteByte('%')
			b.WriteByte(hexChars[c>>4])
			b.WriteByte(hexChars[c&15])
		}
	}
	return b.String()
}

func fqSignEncodeQuery(pairs []fqSignPair) string {
	parts := make([]string, 0, len(pairs))
	for _, p := range pairs {
		parts = append(parts, fqSignEncodeComponent(p.Key)+"="+fqSignEncodeComponent(p.Value))
	}
	return strings.Join(parts, "&")
}

func fqSignRequest(path string, pairs []fqSignPair, nowMillis int64, deviceID, versionName string, body []byte, hasBody bool, entropy *fqSignEntropy) (string, map[string]string) {
	var ent fqSignEntropy
	if entropy != nil {
		ent = *entropy
	} else {
		ent = fqSignDrawEntropy(nowMillis)
	}
	bodyMD5 := make([]byte, 16)
	if hasBody {
		sum := md5.Sum(body)
		bodyMD5 = sum[:]
	}
	query := ""
	var ticket int64
	var khronos uint32
	for offset := int64(0); offset < 32; offset++ {
		ticket = nowMillis + offset
		khronos = uint32(ticket / 1000)
		withTicket := append([]fqSignPair(nil), pairs...)
		withTicket = append(withTicket, fqSignPair{"ts", strconv.FormatUint(uint64(khronos), 10)}, fqSignPair{"_rticket", strconv.FormatInt(ticket, 10)})
		query = fqSignEncodeQuery(withTicket)
		sum := fqSignSM3([]byte(query))
		if fqSignBranchOf(sum, bodyMD5, fqSignLe32(khronos)) != 1 {
			break
		}
	}
	if ent.NowSecs == 0 {
		ent.NowSecs = khronos
	}
	rawURL := "https://reading.snssdk.com" + path + "?" + query
	beKhronos := make([]byte, 4)
	binary.BigEndian.PutUint32(beKhronos, khronos)
	headers := map[string]string{
		"Accept":                    "application/json; charset=utf-8,application/x-protobuf",
		"x-xs-from-web":             "0",
		"x-ss-req-ticket":           strconv.FormatInt(ticket, 10),
		"x-tt-request-tag":          "t=0;n=0",
		"sdk-version":               "2",
		"passport-sdk-version":      "50561",
		"x-vc-bdturing-sdk-version": "3.7.2.cn",
		"x-khronos":                 strconv.FormatUint(uint64(khronos), 10),
		"x-ladon":                   base64.StdEncoding.EncodeToString(beKhronos),
		"x-argus":                   base64.StdEncoding.EncodeToString(fqSignLe32(khronos)),
		"x-gorgon":                  fqSignGorgon(query, body, hasBody, khronos, ent.GorgonRandom),
		"x-helios":                  fqSignHelios(khronos, ent.HeliosRandom),
		"x-medusa":                  fqSignMedusa(rawURL, body, hasBody, khronos, deviceID, versionName, ent),
	}
	if hasBody {
		sum := md5.Sum(body)
		headers["Content-Type"] = "application/json; charset=UTF-8"
		headers["x-ss-stub"] = strings.ToUpper(hex.EncodeToString(sum[:]))
	}
	return query, headers
}

func fqSignDeviceQueryPairs(deviceID, installID, cdid, openUDID string) []fqSignPair {
	return []fqSignPair{
		{"iid", installID},
		{"device_id", deviceID},
		{"ac", "wifi"},
		{"channel", "xiaomi_1967_64"},
		{"aid", fqSignAppID},
		{"app_name", "novelapp"},
		{"cdid", cdid},
		{"version_code", "61732"},
		{"version_name", "6.1.7.32"},
		{"device_platform", "android"},
		{"os", "android"},
		{"ssmix", "a"},
		{"device_type", "23127PN0CC"},
		{"device_brand", "Xiaomi"},
		{"language", "zh"},
		{"os_api", "34"},
		{"os_version", "14"},
		{"manifest_version_code", "61732"},
		{"resolution", "1200*2670"},
		{"dpi", "460"},
		{"update_version_code", "61732"},
		{"host_abi", "arm64-v8a"},
		{"dragon_device_type", "phone"},
		{"pv_player", "61732"},
		{"compliance_status", "0"},
		{"need_personal_recommend", "1"},
		{"player_so_load", "1"},
		{"is_android_pad_screen", "0"},
		{"openudid", openUDID},
	}
}

func fqSignUserAgent() string {
	return "com.dragon.read/61732 (Linux; U; Android 14; zh_CN; 23127PN0CC; Build/UKQ1.230804.001; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)"
}
