import haxe.Json;
import reflaxe.ocaml.reports.OcamlReportJson.encode;
import reflaxe.ocaml.reports.OcamlReportJson.digest;
import reflaxe.ocaml.reports.OcamlReportJson.render;
import reflaxe.ocaml.reports.OcamlReportJson.hashBytes;

/** Independent byte expectations for the report digest encoding on each host. */
class ReportJsonFixture {
	static function main():Void {
		final expected = '{"a":[null,true,false,0,-1,2147483647,-2147483648],"nested":{"a":"quote\\\"\\n","z":"last"},"z":"é"}';
		final first = '{"z":"é","nested":{"z":"last","a":"quote\\\"\\n"},"a":[null,true,false,0,-1,2147483647,-2147483648]}';
		final second = '{"a":[null,true,false,0,-1,2147483647,-2147483648],"z":"é","nested":{"a":"quote\\\"\\n","z":"last"}}';
		// Fixed JSON strings enter and leave the validated serialization boundary here.
		for (source in [first, second]) {
			final actual = encode(Json.parse(source));
			if (actual != expected)
				throw 'Wrong canonical report bytes: $actual';
			// Expected independently from the literal UTF-8 bytes with Python hashlib.
			if (digest(Json.parse(source)) != "sha256:684bf045efe53bb478f8e9ecefe0627c961c978c9b046bd46181b8a9d3d9318d")
				throw "Wrong UTF-8 report digest.";
		}
		if (encode(["second", "first"]) != '["second","first"]')
			throw "Report encoding reordered an array.";
		if (encode(Json.parse('{"é":1,"z":2,"a":3}')) != '{"a":3,"z":2,"é":1}')
			throw "Report encoding used host key order.";
		if (render(Json.parse('{"b":2,"a":1}')) != '{\n  "a": 1,\n  "b": 2\n}')
			throw "Report rendering changed its ordered indentation.";
		if (encode(Json.parse(render(Json.parse(first)))) != expected)
			throw "Report rendering changed a value.";
		if (digest(Json.parse(first)) == digest(Json.parse(StringTools.replace(first, '"last"', '"changed"'))))
			throw "Report digest ignored a changed nested value.";
		var rejected = false;
		try {
			encode(() -> 1);
		} catch (_:haxe.Exception) {
			rejected = true;
		}
		if (!rejected)
			throw "Report encoding accepted a function.";
		Sys.println(expected);
		Sys.println(digest(Json.parse(expected)));
		// Padding edges and every byte value are checked independently by Node.
		final hashes = new Array<String>();
		for (length in [0, 1, 55, 56, 63, 64, 65, 255, 256, 1025]) {
			final bytes = haxe.io.Bytes.alloc(length);
			for (index in 0...length)
				bytes.set(index, index % 256);
			final actual = hashBytes(bytes);
			if (actual != reflaxe.ocaml.util.OcamlSha256.bytes(bytes) || actual != haxe.crypto.Sha256.make(bytes).toHex())
				throw 'OcamlSha256.bytes mismatch for length=$length';
			hashes.push(actual);
		}
		final binary = haxe.io.Bytes.alloc(8);
		for (idx => byteVal in [0x00, 0xFF, 0x80, 0xFE, 0xC0, 0xAF, 0x00, 0x7F])
			binary.set(idx, byteVal);
		if (hashBytes(binary) != haxe.crypto.Sha256.make(binary).toHex())
			throw "OcamlSha256.bytes mismatch on non-UTF-8 binary payload.";
		for (sample in [
			"",
			"a",
			"abc",
			"0123456789012345678901234567890123456789012345678901234",
			"01234567890123456789012345678901234567890123456789012345",
			"0123456789012345678901234567890123456789012345678901234567890123",
			"héllo"
		]) {
			if (reflaxe.ocaml.util.OcamlSha256.encode(sample) != haxe.crypto.Sha256.make(haxe.io.Bytes.ofString(sample)).toHex())
				throw 'OcamlSha256.encode mismatch for sample="$sample"';
		}
		Sys.println(Json.stringify(hashes));
		Sys.println("OCAML_REPORT_JSON:PASS");
	}
}
