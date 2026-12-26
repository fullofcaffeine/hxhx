import haxe.io.Path;
import hxhx.CompilationRequestContext;
import hxhx.Stage3Compiler;
import sys.FileSystem;
import sys.io.File;

/**
	Verify JavaScript `haxe.io.Bytes` `ArrayBuffer`/`Uint8Array` parity against upstream Haxe 4.3.7
	(`haxe_ocaml-xywyo`).

	Exercises the exact behaviors that broke `unit.TestBytes` and `unit.TestIO`:
	- `Bytes.alloc` and `Bytes.ofString` backing `BytesBuffer.addBytes` / `BytesInput.readAll` /
	  `BytesOutput.write` / `writeBytes` / `writeString` with UTF-8 multi-byte characters.
	- `Bytes.ofData(b.getData())` aliasing the backing `ArrayBuffer` and `Bytes.fastGet` reading
	  from `BytesData`.
	- `Bytes.getString` bounds checking (`pos < 0`, `len < 0`, `pos + len > length`).
	- `Bytes.sub`, `Bytes.compare`, `Bytes.compareSub`, and overlapping `Bytes.blit`.
**/
class M14JsBytesArrayBufferParityTest {
	static function main():Void {
		final workDir = ".tmp/m14-js-bytes-arraybuffer-" + Std.string(Math.floor(Sys.time() * 1000)) + "-" + Std.string(Std.random(1000000));
		try {
			FileSystem.createDirectory(workDir);
			final srcDir = Path.join([workDir, "src"]);
			FileSystem.createDirectory(srcDir);
			File.saveContent(Path.join([srcDir, "Main.hx"]), fixtureSource());

			final upstreamJs = Path.join([workDir, "upstream.js"]);
			runChecked(resolveUpstreamHaxe(), ["-cp", srcDir, "-main", "Main", "--js", upstreamJs]);
			final expected = runChecked("node", ["--use-strict", upstreamJs]);

			final outDir = Path.join([workDir, "candidate"]);
			final candidateJs = Path.join([outDir, "out.js"]);
			compileJs([
				"--hxhx-backend",
				"js-native",
				"--hxhx-no-run",
				"--hxhx-out",
				outDir,
				"-cp",
				srcDir,
				"-main",
				"Main",
				"--js",
				candidateJs
			]);
			final actual = runChecked("node", ["--use-strict", candidateJs]);
			if (actual != expected)
				throw "JS Bytes ArrayBuffer parity mismatch:\n--- expected (upstream) ---\n" + expected + "\n--- actual (hxhx) ---\n" + actual;
		} catch (error:haxe.Exception) {
			cleanupDir(workDir);
			throw error;
		}
		cleanupDir(workDir);
		Sys.println("M14_JS_BYTES_ARRAYBUFFER_PARITY:PASS");
	}

	static function fixtureSource():String {
		return [
			"import haxe.io.Bytes;",
			"import haxe.io.BytesBuffer;",
			"import haxe.io.BytesInput;",
			"import haxe.io.BytesOutput;",
			"import haxe.io.Error;",
			"",
			"class Main {",
			"\tstatic function log(label:String, value:String):Void {",
			"\t\tjs.Browser.console.log(label + \"=\" + value);",
			"\t}",
			"\tstatic function expectOutsideBounds(label:String, fn:Void->Void):Void {",
			"\t\tvar caught = \"none\";",
			"\t\ttry {",
			"\t\t\tfn();",
			"\t\t} catch (e:Error) {",
			"\t\t\tcaught = e == Error.OutsideBounds ? \"OutsideBounds\" : Std.string(e);",
			"\t\t} catch (e:Dynamic) {",
			"\t\t\tcaught = \"other:\" + Std.string(e);",
			"\t\t}",
			"\t\tlog(label, caught);",
			"\t}",
			"\tstatic function main():Void {",
			"\t\t// 1. Bytes.ofString + BytesInput.readAll (alloc + BytesBuffer.addBytes)",
			"\t\tfinal utf8 = Bytes.ofString(\"One é accent\");",
			"\t\tfinal inp = new BytesInput(utf8);",
			"\t\tfinal all = inp.readAll();",
			"\t\tlog(\"readAll\", all.toString() + \"#\" + all.length);",
			"",
			"\t\t// 2. BytesOutput write / writeBytes / writeString + BytesInput read back",
			"\t\tfinal out = new BytesOutput();",
			"\t\tfinal src = Bytes.ofString(\"ABCéDEFG\");",
			"\t\tout.write(src);",
			"\t\tout.writeBytes(src, 3, 4);",
			"\t\tout.writeString(\"Héllo World !\");",
			"\t\tfinal combined = out.getBytes();",
			"\t\tfinal reader = new BytesInput(combined);",
			"\t\tlog(\"cmpFull\", Std.string(reader.read(src.length).compare(src)));",
			"\t\tlog(\"cmpSub\", Std.string(reader.read(4).compare(src.sub(3, 4))));",
			"\t\tlog(\"readStr\", reader.readString(14));",
			"",
			"\t\t// 3. BytesBuffer.addBytes with Bytes.alloc + ofData identity/length preservation",
			"\t\tfinal allocated = Bytes.alloc(4);",
			"\t\tallocated.set(0, 65);",
			"\t\tallocated.set(1, 66);",
			"\t\tallocated.set(2, 67);",
			"\t\tallocated.set(3, 68);",
			"\t\tfinal bb = new BytesBuffer();",
			"\t\tbb.addBytes(allocated, 1, 2);",
			"\t\tfinal bbBytes = bb.getBytes();",
			"\t\tfinal bbRoundtrip = Bytes.ofData(bbBytes.getData());",
			"\t\tlog(\"bbAlloc\", bbBytes.toString() + \"#\" + bbBytes.length + \"|\" + Std.string(bbRoundtrip == bbBytes) + \"#\" + bbRoundtrip.length);",
			"",
			"\t\t// 4. Bytes.ofData aliasing + identity + Bytes.fastGet",
			"\t\tfinal b1 = Bytes.ofString(\"AB\");",
			"\t\tfinal data = b1.getData();",
			"\t\tfinal b2 = Bytes.ofData(data);",
			"\t\tb2.set(0, 67);",
			"\t\tlog(\"alias\", b1.getString(0, 2) + \"|\" + b2.getString(0, 2) + \"|\" + Std.string(b1 == b2));",
			"\t\tlog(\"fastGet\", Bytes.fastGet(data, 0) + \",\" + Bytes.fastGet(data, 1));",
			"",
			"\t\t// 5. getString empty slices & bounds checks + alloc/sub/blit OutsideBounds",
			"\t\tlog(\"emptySlice\", \"[\" + b1.getString(0, 0) + \"|\" + b1.getString(2, 0) + \"]\");",
			"\t\texpectOutsideBounds(\"oobNegPos\", () -> b1.getString(-1, 1));",
			"\t\texpectOutsideBounds(\"oobNegLen\", () -> b1.getString(0, -1));",
			"\t\texpectOutsideBounds(\"oobPastEnd\", () -> b1.getString(1, 20));",
			"\t\texpectOutsideBounds(\"oobAlloc\", () -> Bytes.alloc(-1));",
			"\t\texpectOutsideBounds(\"oobSub\", () -> b1.sub(1, 5));",
			"\t\texpectOutsideBounds(\"oobBlit\", () -> b1.blit(1, b1, 0, 5));",
			"",
			"\t\t// 6. sub, compare, overlapping blit, ofHex/toHex",
			"\t\tfinal sub = allocated.sub(1, 2);",
			"\t\tlog(\"sub\", sub.toString() + \"|\" + sub.compare(Bytes.ofString(\"BC\")) + \"|\" + sub.compare(Bytes.ofString(\"AB\")));",
			"\t\tfinal overlap = Bytes.ofString(\"ABCDEF\");",
			"\t\toverlap.blit(1, overlap, 0, 4);",
			"\t\tlog(\"blitOverlap\", overlap.toString());",
			"\t\tfinal hexBytes = Bytes.ofHex(\"4869\");",
			"\t\tlog(\"hex\", hexBytes.toString() + \"|\" + hexBytes.toHex());",
			"\t}",
			"}"
		].join("\n") + "\n";
	}

	static function compileJs(arguments:Array<String>):Void {
		final request = CompilationRequestContext.server(1);
		final code = Stage3Compiler.runRequest(arguments, request);
		final output = new StringBuf();
		for (event in request.output.events())
			output.add(event.text);
		request.close(code == 0);
		if (code != 0)
			throw "hxhx compile failed (" + arguments.join(" ") + "):\n" + output.toString();
	}

	static function resolveUpstreamHaxe():String {
		final configured = Sys.getEnv("HXHX_UPSTREAM_HAXE");
		if (configured != null && configured.length > 0)
			return configured;
		if (FileSystem.exists("node_modules/.bin/haxe"))
			return "node_modules/.bin/haxe";
		return "haxe";
	}

	static function runChecked(executable:String, arguments:Array<String>):String {
		final observed = ObservedProcess.run(executable, arguments, 60);
		if (!observed.succeeded())
			throw "command failed ("
				+ observed.status()
				+ "): "
				+ executable
				+ " "
				+ arguments.join(" ")
				+ "\n"
				+ observed.stdout
				+ observed.stderr;
		return observed.stdout;
	}

	static function cleanupDir(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = Path.join([dir, entry]);
			if (FileSystem.isDirectory(full))
				cleanupDir(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}
}
