package hxhx.macro;

import haxe.io.Eof;
import hxhx.Stage3BuildMacroPreparationError;
import hxhx.macro.ProjectMacroPluginWorkerProtocol.ProjectMacroPluginWorkerMessage;
import hxhxmacrohost.MacroContextWire;
#if ocaml
import sys.io.Process;
#end

/** Active plugin worker handle used by `InProcMacroSession`. */
typedef ProjectMacroPluginSessionClient = {
	final declarations:Array<String>;
	final runDeclaration:(declarationKey:String, payload:String, hostService:String->String) -> String;
	final close:() -> Void;
}

/** Factory that starts a fresh plugin worker for `(artifactPath, pluginId)`. */
typedef ProjectMacroPluginClientStarter = (artifactPath:String, pluginId:String) -> ProjectMacroPluginSessionClient;

/**
	Parent-side client for the self-spawned project-macro plugin worker
	(`Sys.programPath() --hxhx-macro-plugin-worker <artifactPath> <pluginId>`, `haxe_ocaml-xc4n6`).

	Why
	- Spawning the current `hxhx` binary as a dedicated worker child process keeps OCaml Dynlink's
	  process-global runtime tables completely out of the parent compiler process.
	- When a multi-round macro pass discovers macros called by generated modules, the session closes
	  the Round-1 worker and spawns a clean Round-2 worker with the union plugin, preserving Haxe's
	  single-macro-VM static state across all macro calls in that round without Dynlink collisions.
**/
class ProjectMacroPluginWorkerClient {
	#if ocaml
	final proc:Process;
	var closed:Bool;

	function new(proc:Process) {
		this.proc = proc;
		this.closed = false;
	}
	#end

	/**
		Spawn a fresh worker process for `artifactPath` / `pluginId`, wait for its `READY`
		handshake, and return the active `ProjectMacroPluginSessionClient`.
	**/
	public static function start(artifactPath:String, pluginId:String):ProjectMacroPluginSessionClient {
		#if !ocaml
		throw "native macro module loading requires an OCaml-native hxhx artifact";
		#else
		final program = Sys.programPath();
		final proc = new Process(program, ["--hxhx-macro-plugin-worker", artifactPath, pluginId]);
		final client = new ProjectMacroPluginWorkerClient(proc);
		try {
			final declarations = client.awaitReady(artifactPath, pluginId);
			return {
				declarations: declarations,
				runDeclaration: client.runDeclaration,
				close: client.close
			};
		} catch (error:String) {
			client.close();
			throw error;
		} catch (error:haxe.Exception) {
			client.close();
			throw error.message;
		}
		#end
	}

	/**
		Split one worker stdout line into optional plain macro output preceding a framed message
		(for example when a macro called `Sys.print(...)` without a newline before returning or
		calling `Context.*`) and the decoded protocol frame, if any.
	**/
	public static function splitStdoutLine(line:String):{prefix:String, message:Null<ProjectMacroPluginWorkerMessage>} {
		final direct = ProjectMacroPluginWorkerProtocol.decodeLine(line);
		if (direct != null)
			return {prefix: "", message: direct};
		final markerIndex = line.indexOf(ProjectMacroPluginWorkerProtocol.PREFIX);
		if (markerIndex > 0) {
			final embedded = ProjectMacroPluginWorkerProtocol.decodeLine(line.substr(markerIndex));
			if (embedded != null)
				return {prefix: line.substr(0, markerIndex), message: embedded};
		}
		return {prefix: line, message: null};
	}

	#if ocaml
	function awaitReady(artifactPath:String, pluginId:String):Array<String> {
		while (true) {
			final line = readStdoutLine();
			if (line == null)
				throw crashMessage("exited before READY while loading plugin `" + pluginId + "` (" + artifactPath + ")");
			final split = splitStdoutLine(line);
			if (split.message == null) {
				Sys.println(split.prefix);
				continue;
			}
			if (split.prefix.length > 0)
				Sys.print(split.prefix);
			final message = split.message;
			switch message.tag {
				case ProjectMacroPluginWorkerProtocol.TAG_READY:
					return ProjectMacroPluginWorkerProtocol.decodeReady(message.fields);
				case ProjectMacroPluginWorkerProtocol.TAG_ERROR:
					throw ProjectMacroPluginWorkerProtocol.decodeError(message.fields);
				case other:
					throw "project macro plugin worker: unexpected startup message `" + other + "`";
			}
		}
	}

	public function runDeclaration(declarationKey:String, payload:String, hostService:String->String):String {
		if (closed)
			throw "project macro plugin worker is already closed";
		try {
			writeStdinLine(ProjectMacroPluginWorkerProtocol.encodeRun(declarationKey, payload));
		} catch (_:haxe.io.Error) {
			throw crashMessage("failed while sending RUN for `" + declarationKey + "`");
		} catch (_:String) {
			throw crashMessage("failed while sending RUN for `" + declarationKey + "`");
		} catch (_:haxe.Exception) {
			throw crashMessage("failed while sending RUN for `" + declarationKey + "`");
		}
		while (true) {
			final line = readStdoutLine();
			if (line == null)
				throw crashMessage("exited unexpectedly while running `" + declarationKey + "`");
			final split = splitStdoutLine(line);
			if (split.message == null) {
				// Forward ordinary macro stdout (`trace` / `Sys.println`) without breaking RPC framing.
				Sys.println(split.prefix);
				continue;
			}
			if (split.prefix.length > 0)
				Sys.print(split.prefix);
			final message = split.message;
			switch message.tag {
				case ProjectMacroPluginWorkerProtocol.TAG_HOST_REQ:
					final contextRequest = ProjectMacroPluginWorkerProtocol.decodeHostRequest(message.fields);
					final answer = try {
						hostService(contextRequest);
					} catch (error:Stage3BuildMacroPreparationError) {
						if (error.cancelled) {
							close();
							throw error;
						}
						MacroContextWire.respondError(MacroContextWire.ERROR, error.message);
					} catch (_:String) {
						"";
					} catch (_:haxe.Exception) {
						"";
					};
					try {
						writeStdinLine(ProjectMacroPluginWorkerProtocol.encodeHostResponse(answer));
					} catch (_:haxe.io.Error) {
						throw crashMessage("failed while sending HOST_RES during `" + declarationKey + "`");
					} catch (_:String) {
						throw crashMessage("failed while sending HOST_RES during `" + declarationKey + "`");
					} catch (_:haxe.Exception) {
						throw crashMessage("failed while sending HOST_RES during `" + declarationKey + "`");
					}
				case ProjectMacroPluginWorkerProtocol.TAG_RESULT:
					return ProjectMacroPluginWorkerProtocol.decodeResult(message.fields);
				case ProjectMacroPluginWorkerProtocol.TAG_ERROR:
					throw ProjectMacroPluginWorkerProtocol.decodeError(message.fields);
				case other:
					close();
					throw "project macro plugin worker: unexpected message `" + other + "` while running `" + declarationKey + "`";
			}
		}
	}

	public function close():Void {
		if (closed)
			return;
		closed = true;
		try {
			writeStdinLine(ProjectMacroPluginWorkerProtocol.encodeQuit());
		} catch (_:haxe.io.Error) {} catch (_:String) {} catch (_:haxe.Exception) {}
		try {
			proc.close();
		} catch (_:haxe.io.Error) {} catch (_:String) {} catch (_:haxe.Exception) {}
	}

	function writeStdinLine(line:String):Void {
		proc.stdin.writeString(line + "\n", null);
		proc.stdin.flush();
	}

	function readStdoutLine():Null<String> {
		return try {
			proc.stdout.readLine();
		} catch (_:Eof) {
			null;
		} catch (_:haxe.io.Error) {
			null;
		} catch (_:haxe.Exception) {
			null;
		};
	}

	function crashMessage(context:String):String {
		final stderrLines = new Array<String>();
		try {
			while (true)
				stderrLines.push(proc.stderr.readLine());
		} catch (_:Eof) {} catch (_:haxe.io.Error) {} catch (_:String) {} catch (_:haxe.Exception) {}
		final stderr = StringTools.trim(stderrLines.join("\n"));
		// `proc.exitCode()` closes and releases the OCaml `HxProcess` handle (`Process.hx`), so
		// mark `closed = true` before invoking it to prevent a follow-up `close()` from writing to
		// an invalidated handle and masking the real crash diagnostic.
		closed = true;
		final exitCode = try {
			Std.string(proc.exitCode());
		} catch (_:haxe.io.Error) {
			"unknown";
		} catch (_:String) {
			"unknown";
		} catch (_:haxe.Exception) {
			"unknown";
		};
		final suffix = stderr.length > 0 ? " (exit=" + exitCode + "): " + stderr : " (exit=" + exitCode + ")";
		return "project macro plugin worker " + context + suffix;
	}
	#end
}
