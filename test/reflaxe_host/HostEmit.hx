import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.ContextHost;
import haxe.macro.Type;
import sys.FileSystem;

/** Drive Reflaxe's complete lifecycle on the same typed input in two fresh host processes. */
class HostEmit {
	public static function main():Void {
		final output = Sys.getEnv("HOST_EMIT_OUTPUT");
		if (output == null || output.length == 0)
			throw "Missing host output directory";
		final graph = Captured.graph();
		final program = graph.program();
		final paths = Captured.classPath();
		final modules:Map<String, Array<Type>> = [];
		for (type in program) {
			final name = switch type {
				case TInst(ref, _): ref.get().module;
				case TEnum(ref, _): ref.get().module;
				case _: throw "Unexpected fixture declaration";
			}
			modules.set(name, [type]);
		}
		// All captured abstracts are core types. Typedefs are resolved at capture.
		function follow(t:Type, once:Bool):Type {
			return switch t {
				case TMono(_) | TLazy(_) | TType(_, _) | TAbstract(_, [_]): throw 'Unresolved fixture type $t';
				case _: t;
			}
		}
		HostPeer.values = ["ocaml_output" => output, "ocaml_no_build" => "1", "ocaml" => "1"];
		ContextHost.withRequest(HostPeer.call, {
			getMainExpr: () -> graph.mainExpr,
			getDefines: () -> HostPeer.values.copy(),
			getResources: () -> [],
			typeToString: graph.typeToString,
			toComplexType: graph.toComplexType,
			follow: follow,
			followWithAbstracts: follow,
			getClassPath: () -> paths.copy(),
			resolvePath: file -> {
				for (root in paths) {
					final candidate = Path.join([root, file]);
					if (FileSystem.exists(candidate))
						return candidate;
				}
				throw 'Missing fixture classpath file $file';
			},
			getModule: name -> {
				if (!modules.exists(name))
					throw 'Unknown fixture module $name';
				return modules.get(name).copy();
			}
		},
			() -> HostLower.emit(output, [for (name in modules.keys()) Context.getModule(name)[0]]));
	}
}
