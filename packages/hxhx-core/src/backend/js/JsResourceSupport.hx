package backend.js;

import backend.BackendResource;
import haxe.io.Bytes;

/**
	Emit upstream-compatible JavaScript `--resource` metadata (`__resources__()`).

	Why
	- Upstream `haxe.Resource.__init__()` populates `haxe.Resource.content` by calling
	  `untyped __resources__()`, expecting an array of `{name, data}` records where `data`
	  is unpadded standard Base64 decoded on demand by `haxe.crypto.Base64.decode`.
	- Keeping resource validation, Base64 encoding, and JS string escaping out of
	  `JsTargetCore.hx` keeps the target core thin per `MEGA_FILE_GRAVITY_WATCH.md`.
**/
class JsResourceSupport {
	static inline final BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

	/** Emit `function __resources__()` for the program's embedded resources. **/
	public static function emitDefinition(writer:JsWriter, resources:Null<Array<BackendResource>>):Void {
		final entries = new Array<String>();
		final seenNames = new haxe.ds.StringMap<Bool>();
		if (resources != null) {
			for (resource in resources) {
				if (resource == null)
					continue;
				final name = resource.name;
				if (name == null || name.length == 0)
					throw "JavaScript resource requires a non-empty name";
				if (seenNames.exists(name))
					throw "Duplicate resource name " + name;
				seenNames.set(name, true);
				final payload = resource.data == null ? Bytes.alloc(0) : resource.data;
				entries.push("{name: " + quoteJsString(name) + ", data: " + quoteJsString(encodeBase64(payload)) + "}");
			}
		}
		writer.writeln("function __resources__() {");
		writer.pushIndent();
		writer.writeln("return [" + entries.join(", ") + "];");
		writer.popIndent();
		writer.writeln("}");
	}

	/**
		Encode bytes as unpadded standard Base64 matching upstream Haxe 4.3.7 JS resource payloads.
	**/
	public static function encodeBase64(data:Bytes):String {
		if (data == null || data.length == 0)
			return "";
		final length = data.length;
		final out = new StringBuf();
		var i = 0;
		while (i + 2 < length) {
			final b0 = data.get(i);
			final b1 = data.get(i + 1);
			final b2 = data.get(i + 2);
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, (b0 >> 2) & 63));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, ((b0 & 3) << 4) | ((b1 >> 4) & 15)));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, ((b1 & 15) << 2) | ((b2 >> 6) & 3)));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, b2 & 63));
			i += 3;
		}
		final remaining = length - i;
		if (remaining == 1) {
			final b0 = data.get(i);
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, (b0 >> 2) & 63));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, (b0 & 3) << 4));
		} else if (remaining == 2) {
			final b0 = data.get(i);
			final b1 = data.get(i + 1);
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, (b0 >> 2) & 63));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, ((b0 & 3) << 4) | ((b1 >> 4) & 15)));
			out.addChar(StringTools.fastCodeAt(BASE64_ALPHABET, (b1 & 15) << 2));
		}
		return out.toString();
	}

	/**
		Escape a string as an ES5-safe JS double-quoted literal, splitting non-BMP code points
		into UTF-16 surrogate pairs so Unicode resource names stay valid across runtimes.
	**/
	public static function quoteJsString(raw:String):String {
		final text = raw == null ? "" : raw;
		final out = new StringBuf();
		out.add("\"");
		for (i in 0...text.length) {
			final rawCode = text.charCodeAt(i);
			if (rawCode == null)
				continue;
			final code:Int = rawCode;
			switch (code) {
				case 8:
					out.add("\\b");
				case 9:
					out.add("\\t");
				case 10:
					out.add("\\n");
				case 12:
					out.add("\\f");
				case 13:
					out.add("\\r");
				case 34:
					out.add("\\\"");
				case 92:
					out.add("\\\\");
				case _:
					if (code > 0xFFFF) {
						final cp = code - 0x10000;
						final high = 0xD800 + (cp >> 10);
						final low = 0xDC00 + (cp & 0x3FF);
						out.add("\\u" + StringTools.hex(high, 4) + "\\u" + StringTools.hex(low, 4));
					} else if (code < 32 || code > 126) {
						out.add("\\u" + StringTools.hex(code, 4));
					} else {
						out.addChar(code);
					}
			}
		}
		out.add("\"");
		return out.toString();
	}
}
