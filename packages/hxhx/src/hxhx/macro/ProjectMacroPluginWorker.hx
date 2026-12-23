package hxhx.macro;

import haxe.io.Eof;
import haxe.io.Input;
import haxe.io.Output;
import hxhxmacrohost.NativeMacroModuleDynlink;
import hxhxmacrohost.NativeMacroModuleHost;
import hxhxmacrohost.NativeMacroModuleHostAbi;

/** Runtime operations injected into `ProjectMacroPluginWorker.serve` for both native and unit tests. */
typedef ProjectMacroPluginWorkerOps = {
	final loadPlugin:(artifactPath:String, pluginId:String) -> Array<String>;
	final runDeclaration:(declarationKey:String, payload:String) -> String;
	final setHostService:(service:String->String)->Void;
	final clearHost:() -> Void;
}

/**
	Child-process worker (`hxhx --hxhx-macro-plugin-worker <artifactPath> <pluginId>`) that loads
	exactly one validated project-macro plugin and serves declaration calls over stdin/stdout
	(`haxe_ocaml-xc4n6`).

	Why
	- Loading one `.cmxs` / `.cma` per clean child process isolates OCaml Dynlink's global runtime
	  tables and preserves Haxe's single-macro-VM static state across all macro calls within a
	  compilation round.
	- When a macro calls `haxe.macro.Context.*`, the installed host-service callback sends a
	  synchronous `HOST_REQ` frame to the parent compiler and blocks on `HOST_RES`, keeping all
	  compiler state (`MacroState`, `TyperStage`, `MacroContextHostServices`) owned by the parent.
**/
class ProjectMacroPluginWorker {
	public static function run(artifactPath:String, pluginId:String):Int {
		final ops:ProjectMacroPluginWorkerOps = {
			loadPlugin: function(path:String, id:String):Array<String> {
				final snapshot = NativeMacroModuleDynlink.loadAndCapture(path, id);
				return NativeMacroModuleHostAbi.declarationsForPlugin(snapshot, id, path);
			},
			runDeclaration: NativeMacroModuleHost.runDeclaration,
			setHostService: NativeMacroModuleHost.setHostService,
			clearHost: NativeMacroModuleHost.clear
		};
		return serve(artifactPath, pluginId, Sys.stdin(), Sys.stdout(), ops);
	}

	/**
		Serve one plugin over `(input, output)` using `ops`. Returns `0` on clean `QUIT`/EOF,
		`1` if plugin loading fails.
	**/
	public static function serve(artifactPath:String, pluginId:String, input:Input, output:Output, ops:ProjectMacroPluginWorkerOps):Int {
		// Force the host compiler's lazy `HxTypeRegistry.init` before dynlinking a plugin so
		// host startup metadata never overwrites plugin class registrations on first reflection.
		Type.resolveClass("haxe.Exception");
		final declarations = try {
			ops.loadPlugin(artifactPath, pluginId);
		} catch (error:String) {
			writeLine(output, ProjectMacroPluginWorkerProtocol.encodeError(error));
			ops.clearHost();
			return 1;
		} catch (error:haxe.Exception) {
			writeLine(output, ProjectMacroPluginWorkerProtocol.encodeError(error.message));
			ops.clearHost();
			return 1;
		}

		writeLine(output, ProjectMacroPluginWorkerProtocol.encodeReady(declarations));

		while (true) {
			final line = readLineOrNull(input);
			if (line == null) {
				ops.clearHost();
				return 0;
			}
			final message = ProjectMacroPluginWorkerProtocol.decodeLine(line);
			if (message == null)
				continue;
			switch message.tag {
				case ProjectMacroPluginWorkerProtocol.TAG_QUIT:
					ops.clearHost();
					return 0;
				case ProjectMacroPluginWorkerProtocol.TAG_RUN:
					handleRun(message.fields, input, output, ops, noContextService);
				case other:
					writeLine(output, ProjectMacroPluginWorkerProtocol.encodeError("unexpected worker command `" + other + "`"));
			}
		}
	}

	static function handleRun(fields:Map<String, String>, input:Input, output:Output, ops:ProjectMacroPluginWorkerOps,
			previousHostService:String->String):Void {
		final call = try {
			ProjectMacroPluginWorkerProtocol.decodeRun(fields);
		} catch (error:String) {
			writeLine(output, ProjectMacroPluginWorkerProtocol.encodeError(error));
			return;
		}
		function hostService(contextRequest:String):String {
			writeLine(output, ProjectMacroPluginWorkerProtocol.encodeHostRequest(contextRequest));
			while (true) {
				final replyLine = readLineOrNull(input);
				if (replyLine == null)
					throw "project macro plugin worker: parent closed channel while waiting for host service reply";
				final reply = ProjectMacroPluginWorkerProtocol.decodeLine(replyLine);
				if (reply == null)
					continue;
				if (reply.tag == ProjectMacroPluginWorkerProtocol.TAG_HOST_RES)
					return ProjectMacroPluginWorkerProtocol.decodeHostResponse(reply.fields);
				if (reply.tag == ProjectMacroPluginWorkerProtocol.TAG_RUN) {
					// Re-entrant nested macro call triggered while the parent compiler answered a
					// `HOST_REQ` (e.g. `Context.typeof(new MyTuple(...))` invoking `@:genericBuild`
					// on this same worker). Process in strict LIFO order and restore `hostService`.
					handleRun(reply.fields, input, output, ops, hostService);
					continue;
				}
				throw "project macro plugin worker: unexpected message `" + reply.tag + "` while waiting for HOST_RES";
			}
		}
		ops.setHostService(hostService);
		final outcome = try {
			final response = ops.runDeclaration(call.key, call.payload);
			ops.setHostService(previousHostService);
			ProjectMacroPluginWorkerProtocol.encodeResult(response);
		} catch (error:String) {
			ops.setHostService(previousHostService);
			ProjectMacroPluginWorkerProtocol.encodeError(error);
		} catch (error:haxe.Exception) {
			ops.setHostService(previousHostService);
			ProjectMacroPluginWorkerProtocol.encodeError(error.message);
		};
		writeLine(output, outcome);
	}

	static function noContextService(_:String):String
		return "";

	static function writeLine(output:Output, line:String):Void {
		output.writeString(line + "\n", null);
		output.flush();
	}

	static function readLineOrNull(input:Input):Null<String> {
		return try {
			input.readLine();
		} catch (_:Eof) {
			null;
		} catch (_:haxe.io.Error) {
			null;
		};
	}
}
