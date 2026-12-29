package hxhx;

import haxe.io.Eof;
import hxhx.runtime.NullableRuntimeString;

typedef LibrarySpec = {
	/**
		Directories that should be added to the classpath.
	**/
	final classPaths:Array<String>;

	/**
		`-D` defines provided by the library.
	**/
	final defines:Array<String>;

	/**
		`--macro <expr>` initializers provided by the library.
	**/
	final macros:Array<String>;

	/**
		Other flags we do not model yet.
	**/
	final unknownArgs:Array<String>;
};

/**
	Resolve `-lib/--library` specifications with a `lix`-first strategy.

	Resolution order:
	1) `haxe_libraries/<lib>.hxml` (scoped/lix style, walking parent directories)
	2) `lix run-haxelib path <lib>`
	3) `haxelib path <lib>` (fallback compatibility)
**/
class LibraryResolver {
	static function emptySpec():LibrarySpec {
		return {
			classPaths: [],
			defines: [],
			macros: [],
			unknownArgs: []
		};
	}

	static function haxelibBin():String {
		final v = NullableRuntimeString.normalize(Sys.getEnv("HAXELIB_BIN"));
		return (v == null || v.length == 0) ? "haxelib" : v;
	}

	static function lixBin():String {
		final v = NullableRuntimeString.normalize(Sys.getEnv("LIX_BIN"));
		return (v == null || v.length == 0) ? "lix" : v;
	}

	/** Process-free requests require local metadata for the entire dependency tree. */
	public static function resolve(lib:String, cwd:String, seen:Map<String, Bool>, depth:Int, allowProcesses:Bool = true):LibrarySpec {
		if (depth > 25)
			throw "library resolution depth exceeded while resolving: " + lib;

		if (seen.exists(lib))
			return emptySpec();
		seen.set(lib, true);

		final hxmlPath = findScopedHxml(lib, cwd);
		if (hxmlPath.length > 0)
			return resolveFromHxml(hxmlPath, cwd, seen, depth, allowProcesses);

		if (!allowProcesses)
			throw 'Cannot resolve -lib $lib without a subprocess. Provide haxe_libraries/$lib.hxml or use -cp.';
		return resolveViaProcess(lib);
	}

	public static function findScopedHxml(lib:String, cwd:String):String {
		inline function joinPath(base:String, tail:String):String {
			if (base.length == 0)
				return tail;
			if (StringTools.endsWith(base, "/"))
				return base + tail;
			return base + "/" + tail;
		}

		var dir = sys.FileSystem.absolutePath((cwd == null || cwd.length == 0) ? "." : cwd);
		for (_ in 0...10) {
			final candidate = sys.FileSystem.absolutePath(joinPath(dir, "haxe_libraries/" + lib + ".hxml"));
			if (sys.FileSystem.exists(candidate) && !sys.FileSystem.isDirectory(candidate))
				return candidate;
			final parent = sys.FileSystem.absolutePath(joinPath(dir, ".."));
			if (parent == dir)
				break;
			dir = parent;
		}
		return "";
	}

	static function resolveViaProcess(lib:String):LibrarySpec {
		final lixSpec = tryResolveViaCommand(lixBin(), ["run-haxelib", "path", lib]);
		if (lixSpec != null && !isProcessResolutionMiss(lib, lixSpec))
			return lixSpec;

		final haxelibSpec = tryResolveViaCommand(haxelibBin(), ["path", lib]);
		if (haxelibSpec != null && !isProcessResolutionMiss(lib, haxelibSpec))
			return haxelibSpec;

		// Lix and lix-shimmed haxelib can report only a scoped haxe_libraries
		// miss. `--always` forces native haxelib lookup for dev/global libs.
		final haxelibAlwaysSpec = tryResolveViaCommand(haxelibBin(), ["--always", "path", lib]);
		if (haxelibAlwaysSpec != null)
			return haxelibAlwaysSpec;

		throw "failed to resolve -lib " + lib + " via lix or haxelib";
	}

	static function isProcessResolutionMiss(lib:String, spec:LibrarySpec):Bool {
		return isEmptySpec(spec) || isScopedMetadataMiss(lib, spec);
	}

	static function isEmptySpec(spec:LibrarySpec):Bool {
		return spec.classPaths.length == 0 && spec.defines.length == 0 && spec.macros.length == 0 && spec.unknownArgs.length == 0;
	}

	static function isScopedMetadataMiss(lib:String, spec:LibrarySpec):Bool {
		if (spec.classPaths.length > 0 || spec.defines.length > 0 || spec.macros.length > 0)
			return false;
		final prefix = "-lib " + lib + " is missing ";
		for (arg in spec.unknownArgs)
			if (StringTools.startsWith(arg, prefix) && arg.indexOf("haxe_libraries/") >= 0)
				return true;
		return false;
	}

	static function tryResolveViaCommand(bin:String, args:Array<String>):Null<LibrarySpec> {
		var p:Null<sys.io.Process> = null;
		try {
			p = new sys.io.Process(bin, args);
		} catch (_:String) {
			return null;
		}

		final classPaths = new Array<String>();
		final defines = new Array<String>();
		final macros = new Array<String>();
		final unknownArgs = new Array<String>();

		try {
			while (true) {
				final raw = p.stdout.readLine();
				final line = StringTools.trim(raw);
				if (line.length == 0)
					continue;
				if (!StringTools.startsWith(line, "-")) {
					classPaths.push(line);
					continue;
				}

				if (StringTools.startsWith(line, "-D ")) {
					final def = StringTools.trim(line.substr(3));
					if (def.length > 0)
						defines.push(def);
					continue;
				}
				if (StringTools.startsWith(line, "--macro ")) {
					final expr = StringTools.trim(line.substr(8));
					if (expr.length > 0)
						macros.push(expr);
					continue;
				}
				if (StringTools.startsWith(line, "-cp ")) {
					final cp = StringTools.trim(line.substr(4));
					if (cp.length > 0)
						classPaths.push(cp);
					continue;
				}
				if (StringTools.startsWith(line, "--class-path ")) {
					final cp = StringTools.trim(line.substr(13));
					if (cp.length > 0)
						classPaths.push(cp);
					continue;
				}

				unknownArgs.push(line);
			}
		} catch (_:Eof) {}

		final code = p.exitCode();
		if (code != 0)
			return null;

		return {
			classPaths: classPaths,
			defines: defines,
			macros: macros,
			unknownArgs: unknownArgs
		};
	}

	static function resolveFromHxml(hxmlPath:String, cwd:String, seen:Map<String, Bool>, depth:Int, allowProcesses:Bool):LibrarySpec {
		final args = Hxml.parseFile(hxmlPath);
		if (args == null)
			throw "failed to parse library hxml: " + hxmlPath;

		final classPaths = new Array<String>();
		final defines = new Array<String>();
		final macros = new Array<String>();
		final unknownArgs = new Array<String>();

		inline function pushUnique(a:Array<String>, v:String):Void {
			if (v == null || v.length == 0)
				return;
			if (a.indexOf(v) == -1)
				a.push(v);
		}

		var i = 0;
		while (i < args.length) {
			final a = args[i];
			switch (a) {
				case "-cp" | "-p" | "--class-path":
					if (i + 1 < args.length)
						pushUnique(classPaths, args[i + 1]);
					i += 2;
				case "-D":
					if (i + 1 < args.length)
						pushUnique(defines, args[i + 1]);
					i += 2;
				case "--macro":
					if (i + 1 < args.length)
						pushUnique(macros, args[i + 1]);
					i += 2;
				case "-lib" | "--library":
					if (i + 1 >= args.length)
						throw "malformed library hxml (missing value after " + a + "): " + hxmlPath;
					final dep = args[i + 1];
					final depSpec = resolve(dep, cwd, seen, depth + 1, allowProcesses);
					for (cp in depSpec.classPaths)
						pushUnique(classPaths, cp);
					for (d in depSpec.defines)
						pushUnique(defines, d);
					for (m in depSpec.macros)
						pushUnique(macros, m);
					for (u in depSpec.unknownArgs)
						pushUnique(unknownArgs, u);
					i += 2;
				case _:
					if (a != null && a.length > 0 && StringTools.startsWith(a, "-"))
						pushUnique(unknownArgs, a);
					i += 1;
			}
		}

		return {
			classPaths: classPaths,
			defines: defines,
			macros: macros,
			unknownArgs: unknownArgs
		};
	}
}
