package reflaxe.ocaml.util;

#if (macro || eval)
import haxe.ds.Vector;
#end
import haxe.io.Bytes;

/**
	Computes lowercase SHA-256 digests without the macro-evaluator allocation cost
	of `haxe.crypto.Sha256`.

	Why this helper exists:
	- Inside Haxe's macro evaluator, `haxe.crypto.Sha256.encode` and
	  `haxe.crypto.Sha256.make` expand the complete input into an integer array and
	  emulate 32-bit addition in interpreted code. Across thousands of lowered
	  records and full generated OCaml files in large programs such as `hxhx`, that
	  allocation churn dominates OCaml major GC time.
	- Every mode (macro, eval, standalone host, and native targets) hashes the
	  exact UTF-8 bytes of `value` (FIPS 180-4), so stock-Haxe macro builds and
	  native `-D reflaxe_host` builds always produce byte-identical digests for
	  both ASCII and non-ASCII inputs.
	- For raw `Bytes` (`bytes`), `#if neko` uses native `sys.ssl.Digest`,
	  `#if (macro || eval)` streams one 64-byte block at a time with native 32-bit
	  evaluator bitwise operations (FIPS 180-4, matching `haxe.crypto.Sha256.make`),
	  and other targets fall back to `haxe.crypto.Sha256.make`.
**/
class OcamlSha256 {
	#if (macro || eval)
	static final ROUND_CONSTANTS:Vector<Int> = Vector.fromArrayCopy([
		0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
		0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
		0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
		0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
		0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
		0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
		0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
		0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
	]);

	static final HEX_CODES:Vector<Int> = Vector.fromArrayCopy([48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 97, 98, 99, 100, 101, 102]);
	static final WORDS:Vector<Int> = new Vector<Int>(64);
	static final HEX_OUT:Bytes = Bytes.alloc(64);
	#end

	/** Returns the lowercase 64-character FIPS 180-4 SHA-256 digest of `value`'s UTF-8 bytes. **/
	public static inline function encode(value:String):String {
		return bytes(Bytes.ofString(value));
	}

	/**
		Keep the macro evaluator's length-prefixed digest fields on every host.
		Eval counts Unicode code points. Other hosts may count UTF-16 units or
		bytes, so count the leading bytes of UTF-8 sequences there.
	**/
	public static function frame(value:String):String {
		#if (macro || eval)
		final length = value.length;
		#else
		final data = Bytes.ofString(value);
		var length = 0;
		for (index in 0...data.length)
			if ((data.get(index) & 0xc0) != 0x80)
				length++;
		#end
		return length + ":" + value;
	}

	/** Returns the lowercase 64-character FIPS 180-4 SHA-256 digest of exact `value` bytes. **/
	public static inline function bytes(value:Bytes):String {
		#if neko
		return sys.ssl.Digest.make(value, sys.ssl.DigestAlgorithm.SHA256).toHex();
		#elseif (macro || eval)
		return encodeBytesEval(value);
		#else
		return haxe.crypto.Sha256.make(value).toHex();
		#end
	}

	#if (macro || eval)
	static function encodeBytesEval(value:Bytes):String {
		final data = value.getData();
		final inputLength = value.length;
		final blockCount = (inputLength + 72) >>> 6;
		final paddedLength = blockCount << 6;
		final bitLengthLow = (inputLength << 3) | 0;
		final bitLengthHigh = inputLength >>> 29;
		final words = WORDS;
		final roundConstants = ROUND_CONSTANTS;

		var h0 = 0x6A09E667;
		var h1 = 0xBB67AE85;
		var h2 = 0x3C6EF372;
		var h3 = 0xA54FF53A;
		var h4 = 0x510E527F;
		var h5 = 0x9B05688C;
		var h6 = 0x1F83D9AB;
		var h7 = 0x5BE0CD19;

		var block = 0;
		while (block < blockCount) {
			final blockOffset = block << 6;
			if (blockOffset + 64 <= inputLength) {
				var index = 0;
				var byteOffset = blockOffset;
				while (index < 16) {
					final b0 = Bytes.fastGet(data, byteOffset);
					final b1 = Bytes.fastGet(data, byteOffset + 1);
					final b2 = Bytes.fastGet(data, byteOffset + 2);
					final b3 = Bytes.fastGet(data, byteOffset + 3);
					words[index] = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
					index++;
					byteOffset += 4;
				}
			} else {
				var index = 0;
				while (index < 16) {
					final byteOffset = blockOffset + (index << 2);
					final b0 = paddedByte(data, inputLength, byteOffset, paddedLength, bitLengthLow, bitLengthHigh);
					final b1 = paddedByte(data, inputLength, byteOffset + 1, paddedLength, bitLengthLow, bitLengthHigh);
					final b2 = paddedByte(data, inputLength, byteOffset + 2, paddedLength, bitLengthLow, bitLengthHigh);
					final b3 = paddedByte(data, inputLength, byteOffset + 3, paddedLength, bitLengthLow, bitLengthHigh);
					words[index] = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
					index++;
				}
			}
			var index = 16;
			while (index < 64) {
				final previous15 = words[index - 15];
				final previous2 = words[index - 2];
				final sigma0 = ((previous15 >>> 7) | (previous15 << 25)) ^ ((previous15 >>> 18) | (previous15 << 14)) ^ (previous15 >>> 3);
				final sigma1 = ((previous2 >>> 17) | (previous2 << 15)) ^ ((previous2 >>> 19) | (previous2 << 13)) ^ (previous2 >>> 10);
				words[index] = (words[index - 16] + sigma0 + words[index - 7] + sigma1) | 0;
				index++;
			}

			var a = h0;
			var b = h1;
			var c = h2;
			var d = h3;
			var e = h4;
			var f = h5;
			var g = h6;
			var h = h7;
			index = 0;
			while (index < 64) {
				final sigma1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
				final choice = (e & f) ^ (~e & g);
				final temporary1 = (h + sigma1 + choice + roundConstants[index] + words[index]) | 0;
				final sigma0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
				final majority = (a & b) ^ (a & c) ^ (b & c);
				h = g;
				g = f;
				f = e;
				e = (d + temporary1) | 0;
				d = c;
				c = b;
				b = a;
				a = (temporary1 + sigma0 + majority) | 0;
				index++;
			}

			h0 = (h0 + a) | 0;
			h1 = (h1 + b) | 0;
			h2 = (h2 + c) | 0;
			h3 = (h3 + d) | 0;
			h4 = (h4 + e) | 0;
			h5 = (h5 + f) | 0;
			h6 = (h6 + g) | 0;
			h7 = (h7 + h) | 0;
			block++;
		}

		writeHex32(HEX_OUT, 0, h0);
		writeHex32(HEX_OUT, 8, h1);
		writeHex32(HEX_OUT, 16, h2);
		writeHex32(HEX_OUT, 24, h3);
		writeHex32(HEX_OUT, 32, h4);
		writeHex32(HEX_OUT, 40, h5);
		writeHex32(HEX_OUT, 48, h6);
		writeHex32(HEX_OUT, 56, h7);
		return HEX_OUT.getString(0, 64);
	}

	static inline function paddedByte(data:haxe.io.BytesData, inputLength:Int, index:Int, paddedLength:Int, bitLengthLow:Int, bitLengthHigh:Int):Int {
		if (index < inputLength)
			return Bytes.fastGet(data, index);
		if (index == inputLength)
			return 0x80;
		final distanceFromEnd = paddedLength - 1 - index;
		if (distanceFromEnd < 0 || distanceFromEnd > 7)
			return 0;
		final shift = (distanceFromEnd & 3) << 3;
		return distanceFromEnd < 4 ? (bitLengthLow >>> shift) & 0xFF : (bitLengthHigh >>> shift) & 0xFF;
	}

	static inline function writeHex32(out:Bytes, offset:Int, word:Int):Void {
		final hex = HEX_CODES;
		out.set(offset, hex[(word >>> 28) & 0xF]);
		out.set(offset + 1, hex[(word >>> 24) & 0xF]);
		out.set(offset + 2, hex[(word >>> 20) & 0xF]);
		out.set(offset + 3, hex[(word >>> 16) & 0xF]);
		out.set(offset + 4, hex[(word >>> 12) & 0xF]);
		out.set(offset + 5, hex[(word >>> 8) & 0xF]);
		out.set(offset + 6, hex[(word >>> 4) & 0xF]);
		out.set(offset + 7, hex[word & 0xF]);
	}
	#end
}
