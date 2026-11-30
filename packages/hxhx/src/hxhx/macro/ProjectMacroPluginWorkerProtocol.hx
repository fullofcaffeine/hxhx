package hxhx.macro;

/** One decoded protocol frame exchanged between `hxhx` and its self-spawned plugin worker. */
typedef ProjectMacroPluginWorkerMessage = {
	final tag:String;
	final fields:Map<String, String>;
}

/**
	Line-oriented, length-prefixed protocol between `hxhx` and its self-spawned project-macro
	plugin worker (`Sys.programPath() --hxhx-macro-plugin-worker <artifactPath> <pluginId>`,
	`haxe_ocaml-xc4n6`).

	Why
	- OCaml Dynlink mutates process-global runtime metadata tables (`HxMethodDispatch`, `HxType`,
	  `HxDynamic`, `HxReflect`, etc.) and cannot unload `.cmxs` artifacts. Loading project-macro
	  plugins inside a dedicated `hxhx` worker child process keeps the compiler host process clean
	  across multi-round plugin rebuilds and compilation-server requests, while guaranteeing the
	  worker shares the exact same OCaml runtime ABI and `executableDigest` as the parent.
	- Prefixing every protocol line with `PREFIX` lets user `Sys.println` / `trace` output from
	  macro code pass through stdout without corrupting RPC framing.
	- Using `MacroProtocol.encodeLen` / `kvParse` escapes newlines and length-prefixes every field,
	  so arbitrary `MacroSyntaxWire` and `MacroContextWire` payloads travel losslessly on one line.
**/
class ProjectMacroPluginWorkerProtocol {
	public static inline final PREFIX:String = "HXHX_MACRO_PLUGIN_WORKER_V1 ";
	public static inline final TAG_READY:String = "READY";
	public static inline final TAG_RUN:String = "RUN";
	public static inline final TAG_HOST_REQ:String = "HOST_REQ";
	public static inline final TAG_HOST_RES:String = "HOST_RES";
	public static inline final TAG_RESULT:String = "RESULT";
	public static inline final TAG_ERROR:String = "ERROR";
	public static inline final TAG_QUIT:String = "QUIT";

	static function encode(tag:String, parts:Array<String>):String {
		return parts.length == 0 ? PREFIX + tag : PREFIX + tag + " " + parts.join(" ");
	}

	public static function encodeReady(declarations:Array<String>):String {
		final parts = [MacroProtocol.encodeLen("c", Std.string(declarations.length))];
		for (index in 0...declarations.length)
			parts.push(MacroProtocol.encodeLen("d" + index, declarations[index]));
		return encode(TAG_READY, parts);
	}

	public static function decodeReady(fields:Map<String, String>):Array<String> {
		if (!fields.exists("c"))
			throw "project macro plugin worker: invalid READY declaration count `null`";
		final countText = fields.get("c");
		final count = Std.parseInt(countText);
		if (count == null || count < 0)
			throw "project macro plugin worker: invalid READY declaration count `" + Std.string(countText) + "`";
		final declarations = new Array<String>();
		for (index in 0...count) {
			final key = "d" + index;
			if (!fields.exists(key))
				throw "project macro plugin worker: READY missing declaration `" + key + "`";
			declarations.push(fields.get(key));
		}
		return declarations;
	}

	public static function encodeRun(declarationKey:String, payload:String):String {
		return encode(TAG_RUN, [
			MacroProtocol.encodeLen("k", declarationKey),
			MacroProtocol.encodeLen("p", payload)
		]);
	}

	public static function decodeRun(fields:Map<String, String>):{key:String, payload:String} {
		if (!fields.exists("k") || !fields.exists("p"))
			throw "project macro plugin worker: RUN requires `k` and `p` fields";
		return {key: fields.get("k"), payload: fields.get("p")};
	}

	public static function encodeHostRequest(request:String):String
		return encode(TAG_HOST_REQ, [MacroProtocol.encodeLen("q", request)]);

	public static function decodeHostRequest(fields:Map<String, String>):String
		return fields.exists("q") ? fields.get("q") : "";

	public static function encodeHostResponse(response:String):String
		return encode(TAG_HOST_RES, [MacroProtocol.encodeLen("a", response)]);

	public static function decodeHostResponse(fields:Map<String, String>):String
		return fields.exists("a") ? fields.get("a") : "";

	public static function encodeResult(response:String):String
		return encode(TAG_RESULT, [MacroProtocol.encodeLen("r", response)]);

	public static function decodeResult(fields:Map<String, String>):String
		return fields.exists("r") ? fields.get("r") : "";

	public static function encodeError(message:String):String
		return encode(TAG_ERROR, [MacroProtocol.encodeLen("m", message == null ? "" : message)]);

	public static function decodeError(fields:Map<String, String>):String
		return fields.exists("m") ? fields.get("m") : "unknown project macro plugin worker error";

	public static function encodeQuit():String
		return encode(TAG_QUIT, []);

	static function isKnownTag(tag:String):Bool {
		return switch tag {
			case TAG_READY | TAG_RUN | TAG_HOST_REQ | TAG_HOST_RES | TAG_RESULT | TAG_ERROR | TAG_QUIT:
				true;
			case _:
				false;
		};
	}

	/**
		Decode one stdout/stdin line. Returns `null` for non-protocol lines (such as user `trace`
		or `Sys.println` output from a macro), which the client forwards without breaking framing.
	**/
	public static function decodeLine(line:Null<String>):Null<ProjectMacroPluginWorkerMessage> {
		if (line == null)
			return null;
		final clean = StringTools.endsWith(line, "\r") ? line.substr(0, line.length - 1) : line;
		if (!StringTools.startsWith(clean, PREFIX))
			return null;
		final rest = clean.substr(PREFIX.length);
		final space = rest.indexOf(" ");
		final tag = space < 0 ? rest : rest.substr(0, space);
		if (!isKnownTag(tag))
			return null;
		final tail = space < 0 ? "" : rest.substr(space + 1);
		return {tag: tag, fields: MacroProtocol.kvParse(tail)};
	}
}
