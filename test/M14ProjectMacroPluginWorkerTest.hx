import haxe.io.Bytes;
import haxe.io.BytesInput;
import haxe.io.BytesOutput;
import hxhx.CompilationRequestContext;
import hxhx.Stage3BuildMacroPreparer;
import hxhx.macro.InProcMacroSession;
import hxhx.macro.ProjectMacroPluginWorker;
import hxhx.macro.ProjectMacroPluginWorkerClient;
import hxhx.macro.ProjectMacroPluginWorkerProtocol;

/**
	Unit tests for the A2-Union self-spawned project-macro plugin worker and multi-round rerun
	isolation (`haxe_ocaml-xc4n6`).

	Covers:
	1. `ProjectMacroPluginWorkerProtocol` length-prefixed framing for every message kind (including
	   multiline payloads and `Sys.print` output without a trailing newline before a frame).
	2. `ProjectMacroPluginWorker.serve` lifecycle: startup `READY`, synchronous `HOST_REQ`/`HOST_RES`
	   callbacks during `RUN`, recoverable macro error isolation, clean `QUIT`, and load failure.
	3. `InProcMacroSession` multi-round worker replacement: Round 2 closes Round 1 cleanly, swaps
	   the declaration table to the union plugin, and `close()` shuts down the active worker.
	4. `ModuleLoader` missing-type attempt snapshot/restore so Round-1 missing-type lookups do not
	   suppress Round-2 hooks.
	5. `Stage3BuildMacroPreparer` prepared-module snapshot/restore so Round-1 lazy modules are
	   evicted on rerun while pre-round prepared modules stay cached.
**/
class M14ProjectMacroPluginWorkerTest {
	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function checkProtocolAndSplit():Void {
		final readyLine = ProjectMacroPluginWorkerProtocol.encodeReady(["Builder.generate", "pack.Helper.twice"]);
		final readyMsg = ProjectMacroPluginWorkerProtocol.decodeLine(readyLine);
		require(readyMsg != null && readyMsg.tag == ProjectMacroPluginWorkerProtocol.TAG_READY, "READY frame did not decode");
		final decls = ProjectMacroPluginWorkerProtocol.decodeReady(readyMsg.fields);
		require(decls.length == 2 && decls[0] == "Builder.generate" && decls[1] == "pack.Helper.twice", "READY declarations mismatch");

		final emptyReady = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeReady([]));
		require(emptyReady != null && ProjectMacroPluginWorkerProtocol.decodeReady(emptyReady.fields).length == 0, "empty READY mismatch");

		final complexPayload = "line1=a:b\nline2 with spaces\nfinal";
		final runMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeRun("Helper.twice", complexPayload));
		require(runMsg != null && runMsg.tag == ProjectMacroPluginWorkerProtocol.TAG_RUN, "RUN frame did not decode");
		final decodedRun = ProjectMacroPluginWorkerProtocol.decodeRun(runMsg.fields);
		require(decodedRun.key == "Helper.twice" && decodedRun.payload == complexPayload, "RUN round-trip lost data");

		final hostReqMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeHostRequest("C\ncontext.typeof\n1"));
		require(hostReqMsg != null && ProjectMacroPluginWorkerProtocol.decodeHostRequest(hostReqMsg.fields) == "C\ncontext.typeof\n1",
			"HOST_REQ round-trip failed");

		final hostResMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeHostResponse("R\nInt"));
		require(hostResMsg != null
			&& ProjectMacroPluginWorkerProtocol.decodeHostResponse(hostResMsg.fields) == "R\nInt", "HOST_RES round-trip failed");

		final resultMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeResult("ok:\n42"));
		require(resultMsg != null
			&& ProjectMacroPluginWorkerProtocol.decodeResult(resultMsg.fields) == "ok:\n42", "RESULT round-trip failed");

		final errMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeError("boom: line 1\nline 2"));
		require(errMsg != null
			&& ProjectMacroPluginWorkerProtocol.decodeError(errMsg.fields) == "boom: line 1\nline 2", "ERROR round-trip failed");

		final quitMsg = ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.encodeQuit());
		require(quitMsg != null && quitMsg.tag == ProjectMacroPluginWorkerProtocol.TAG_QUIT, "QUIT round-trip failed");

		require(ProjectMacroPluginWorkerProtocol.decodeLine("plain macro trace line") == null, "plain output must not decode as protocol");
		require(ProjectMacroPluginWorkerProtocol.decodeLine(ProjectMacroPluginWorkerProtocol.PREFIX + "UNKNOWN k=1:x") == null,
			"unknown protocol tag must not decode as a protocol frame");

		final plainSplit = ProjectMacroPluginWorkerClient.splitStdoutLine("trace: hello");
		require(plainSplit.message == null && plainSplit.prefix == "trace: hello", "plain split mismatch");

		final directSplit = ProjectMacroPluginWorkerClient.splitStdoutLine(readyLine);
		require(directSplit.message != null && directSplit.prefix == "", "direct split mismatch");

		final mixedSplit = ProjectMacroPluginWorkerClient.splitStdoutLine("partial-print:" + resultMsgLine());
		require(mixedSplit.prefix == "partial-print:"
			&& mixedSplit.message != null
			&& mixedSplit.message.tag == ProjectMacroPluginWorkerProtocol.TAG_RESULT
			&& ProjectMacroPluginWorkerProtocol.decodeResult(mixedSplit.message.fields) == "value",
			"mixed Sys.print + frame split mismatch");
	}

	static function resultMsgLine():String
		return ProjectMacroPluginWorkerProtocol.encodeResult("value");

	static function checkWorkerServeLoop():Void {
		// Happy path: READY -> RUN with two synchronous HOST_REQ/HOST_RES callbacks -> failing RUN -> second RUN -> QUIT.
		final scriptLines = [
			ProjectMacroPluginWorkerProtocol.encodeRun("Builder.generate", "arg-1"),
			ProjectMacroPluginWorkerProtocol.encodeHostResponse("ans-1"),
			ProjectMacroPluginWorkerProtocol.encodeHostResponse("ans-2"),
			ProjectMacroPluginWorkerProtocol.encodeRun("Builder.fail", "bad"),
			ProjectMacroPluginWorkerProtocol.encodeRun("Helper.twice", "21"),
			ProjectMacroPluginWorkerProtocol.encodeQuit()
		];
		final input = new BytesInput(Bytes.ofString(scriptLines.join("\n") + "\n"));
		final output = new BytesOutput();
		var activeService:String->String = _ -> "";
		var clearCount = 0;
		final exitCode = ProjectMacroPluginWorker.serve("union.cmxs", "p.union", input, output, {
			loadPlugin: function(path:String, id:String):Array<String> {
				require(path == "union.cmxs" && id == "p.union", "unexpected loadPlugin args");
				return ["Builder.generate", "Helper.twice"];
			},
			setHostService: function(service:String->String):Void {
				activeService = service;
			},
			runDeclaration: function(key:String, payload:String):String {
				return switch key {
					case "Builder.generate":
						final a = activeService("req-1:" + payload);
						final b = activeService("req-2:" + a);
						"built:" + b;
					case "Builder.fail":
						throw "macro exploded";
					case "Helper.twice":
						"twice:" + payload;
					case _:
						throw "unknown key " + key;
				};
			},
			clearHost: function():Void {
				clearCount++;
			}
		});
		require(exitCode == 0, "worker serve expected exit code 0, got " + exitCode);
		require(clearCount == 1, "worker serve must clear host once on QUIT");
		// Host service must have been reset after the calls finished.
		require(activeService("after-quit") == "", "worker must reset host service after RUN");

		final emitted = StringTools.trim(output.getBytes().toString()).split("\n");
		require(emitted.length == 6, "expected 6 worker frames, got " + emitted.length);
		final f0 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[0]);
		final f1 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[1]);
		final f2 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[2]);
		final f3 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[3]);
		final f4 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[4]);
		final f5 = ProjectMacroPluginWorkerProtocol.decodeLine(emitted[5]);
		require(f0 != null && f0.tag == ProjectMacroPluginWorkerProtocol.TAG_READY, "frame 0 must be READY");
		require(f1 != null
			&& f1.tag == ProjectMacroPluginWorkerProtocol.TAG_HOST_REQ
			&& ProjectMacroPluginWorkerProtocol.decodeHostRequest(f1.fields) == "req-1:arg-1",
			"frame 1 mismatch");
		require(f2 != null
			&& f2.tag == ProjectMacroPluginWorkerProtocol.TAG_HOST_REQ
			&& ProjectMacroPluginWorkerProtocol.decodeHostRequest(f2.fields) == "req-2:ans-1",
			"frame 2 mismatch");
		require(f3 != null
			&& f3.tag == ProjectMacroPluginWorkerProtocol.TAG_RESULT
			&& ProjectMacroPluginWorkerProtocol.decodeResult(f3.fields) == "built:ans-2",
			"frame 3 mismatch");
		require(f4 != null
			&& f4.tag == ProjectMacroPluginWorkerProtocol.TAG_ERROR
			&& ProjectMacroPluginWorkerProtocol.decodeError(f4.fields) == "macro exploded",
			"frame 4 mismatch");
		require(f5 != null
			&& f5.tag == ProjectMacroPluginWorkerProtocol.TAG_RESULT
			&& ProjectMacroPluginWorkerProtocol.decodeResult(f5.fields) == "twice:21",
			"frame 5 mismatch");

		// Startup load failure path: emits ERROR, clears host, returns exit code 1.
		final failOutput = new BytesOutput();
		var failCleared = 0;
		final failExit = ProjectMacroPluginWorker.serve("missing.cmxs", "p.missing", new BytesInput(Bytes.ofString("")), failOutput, {
			loadPlugin: function(_, _):Array<String> {
				throw "cannot load missing.cmxs";
			},
			setHostService: _ -> {},
			runDeclaration: (_, _) -> "",
			clearHost: () -> failCleared++
		});
		require(failExit == 1, "load failure must return exit code 1");
		require(failCleared == 1, "load failure must clear host");
		final failFrame = ProjectMacroPluginWorkerProtocol.decodeLine(StringTools.trim(failOutput.getBytes().toString()));
		require(failFrame != null
			&& failFrame.tag == ProjectMacroPluginWorkerProtocol.TAG_ERROR
			&& ProjectMacroPluginWorkerProtocol.decodeError(failFrame.fields) == "cannot load missing.cmxs",
			"load failure frame mismatch");
	}

	static function checkSessionWorkerReplacement():Void {
		final events = new Array<String>();
		var round = 0;
		final session = new InProcMacroSession(function(artifactPath:String, pluginId:String):ProjectMacroPluginSessionClient {
			round++;
			events.push("start:" + pluginId + ":" + artifactPath);
			if (pluginId == "p.fail")
				throw "worker startup refused";
			final id = pluginId;
			final decls = id == "p.round1" ? ["Builder.generate"] : ["Builder.generate", "Helper.twice"];
			return {
				declarations: decls,
				runDeclaration: function(key:String, payload:String, _):String {
					events.push("run:" + id + ":" + key);
					return payload;
				},
				close: function():Void {
					events.push("close:" + id);
				}
			};
		});

		final d1 = session.loadNativeModule("round1.cmxs", "p.round1");
		require(d1.length == 1 && d1[0] == "Builder.generate", "round 1 declarations mismatch");

		final d2 = session.loadNativeModule("round2.cmxs", "p.round2");
		require(d2.length == 2 && d2[1] == "Helper.twice", "round 2 union declarations mismatch");
		require(events.indexOf("close:p.round1") >= 0, "loading round 2 must close round 1 worker first");

		// A failed reload must still close the prior worker cleanly.
		var reloadErr = "";
		try {
			session.loadNativeModule("bad.cmxs", "p.fail");
		} catch (error:String) {
			reloadErr = error;
		}
		require(reloadErr == "worker startup refused", "failed reload did not surface error: " + reloadErr);
		require(events.indexOf("close:p.round2") >= 0, "failed reload must have closed round 2 worker");

		// Closing an already-empty session must be a safe no-op.
		session.close();
		require(round == 3, "expected 3 worker start attempts");
	}

	static function checkModuleLoaderAttemptSnapshot():Void {
		final index = new TyperIndex();
		final hookCalls = new Array<String>();
		final loader = new ModuleLoader([], new haxe.ds.StringMap<String>(), index, function(modulePath:String):Bool {
			hookCalls.push(modulePath);
			return false;
		});

		loader.ensureTypeAvailable("pre.Missing", "", []);
		require(hookCalls.length == 1 && hookCalls[0] == "pre.Missing", "pre-snapshot missing hook should fire once");

		final snap = loader.snapshotTypeNotFoundAttempts();
		loader.ensureTypeAvailable("round1.Missing", "", []);
		require(hookCalls.length == 2 && hookCalls[1] == "round1.Missing", "round-1 missing hook should fire once");

		// While un-restored, a second lookup is suppressed.
		loader.ensureTypeAvailable("round1.Missing", "", []);
		require(hookCalls.length == 2, "duplicate missing lookup should be suppressed before restore");

		// After restoring the pre-round snapshot, round1.Missing fires again while pre.Missing stays recorded.
		loader.restoreTypeNotFoundAttempts(snap);
		loader.ensureTypeAvailable("pre.Missing", "", []);
		require(hookCalls.length == 2, "pre-snapshot attempt must stay suppressed after restore");
		loader.ensureTypeAvailable("round1.Missing", "", []);
		require(hookCalls.length == 3 && hookCalls[2] == "round1.Missing", "round-1 attempt must be cleared on restore");
	}

	static function checkBuildMacroPreparerSnapshot():Void {
		final req = new CompilationRequestContext(1, true, false);
		final preparer = new Stage3BuildMacroPreparer("inproc", false, false, [], req, null);
		final preMod = new ResolvedModule("PreMod", "PreMod.hx", ParserStage.parse("class PreMod {}", "PreMod.hx"));
		final round1Mod = new ResolvedModule("Round1Mod", "Round1Mod.hx", ParserStage.parse("class Round1Mod {}", "Round1Mod.hx"));
		final round2Mod = new ResolvedModule("Round1Mod", "Round1Mod.hx", ParserStage.parse("class Round1Mod { static var x = 1; }", "Round1Mod.hx"));

		final prePrepared = preparer.prepare(preMod);
		final snap = preparer.snapshotPreparedModules();
		final r1Prepared = preparer.prepare(round1Mod);
		require(r1Prepared == round1Mod, "round-1 prepare should cache round1Mod");
		require(preparer.prepare(round2Mod) == round1Mod, "before restore, prepare must return cached round1Mod");

		preparer.restorePreparedModules(snap);
		require(preparer.prepare(preMod) == prePrepared, "pre-snapshot prepared module must remain cached");
		require(preparer.prepare(round2Mod) == round2Mod, "after restore, round-1 prepared module must be evicted");
		preparer.close();
		req.close();
	}

	static function main():Void {
		checkProtocolAndSplit();
		checkWorkerServeLoop();
		checkSessionWorkerReplacement();
		checkModuleLoaderAttemptSnapshot();
		checkBuildMacroPreparerSnapshot();
		Sys.println("M14_PROJECT_MACRO_PLUGIN_WORKER:PASS");
	}
}
