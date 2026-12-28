package wire;

import haxe.io.Bytes;
import haxe.macro.Context;
import haxe.macro.ContextHost;
import haxe.macro.Type;
import hxhxmacrohost.MacroContextWire as Wire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader as Reader;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypedExprWire;
import wire.Protocol;

/**
	One compiler process per typed program. Stock Haxe owns type queries and
	delayed records. No source parser, application class path or subprocess
	is needed in the standalone executable.
**/
class Compiler {
	final defines:Map<String, String> = [];
	final normalizedDefines:Map<String, String> = [];
	final resources:Map<String, Bytes> = [];
	final replies:Map<String, String> = [];
	final paths:Array<String>;
	final program:Array<Type>;
	final mainHandle:Null<Int>;
	final wire:MacroTypeWire;
	var ipc:Float = 0;
	var mainExpr:Null<TypedExpr>;

	static function main():Void {
		try {
			final session = new Compiler();
			session.run();
			send(DONE);
		} catch (error:haxe.Exception) {
			// A wrapped native exception otherwise loses its message at process exit.
			Sys.stderr().writeString("WireHost failed: " + error.message + "\n");
			Sys.exit(1);
		}
	}

	function new() {
		// Use Context's decoder so getType and the initial program share ref identities.
		wire = @:privateAccess Context.types;
		send(BEGIN);
		final reader = Wire.value(receive());
		paths = Wire.readStringsFrom(reader);
		for (_ in 0...reader.count()) {
			final key = reader.string();
			final value = reader.string();
			defines.set(key, value);
			normalizedDefines.set(normalizeDefine(key), value);
		}
		for (_ in 0...reader.count()) {
			final key = reader.string();
			resources.set(key, Bytes.ofHex(reader.string()));
		}
		program = types(reader);
		mainHandle = reader.absent() ? null : reader.int();
		reader.finish();
	}

	function types(reader:Reader):Array<Type> {
		final result:Array<Type> = [];
		for (_ in 0...reader.count())
			result.push(wire.readType(reader));
		return result;
	}

	function getMainExpr():Null<TypedExpr> {
		if (mainHandle != null && mainExpr == null)
			mainExpr = MacroTypedExprWire.method(wire, mainHandle);
		return mainExpr;
	}

	function resolve(file:String):String {
		final request = Wire.request(RESOLVE);
		request.string(file);
		final reader = Wire.value(call(request.toString()));
		final path = reader.string();
		reader.finish();
		return path;
	}

	function getModule(name:String):Array<Type> {
		final request = Wire.request(MODULE);
		request.string(name);
		final reader = Wire.value(call(request.toString()));
		final result = types(reader);
		reader.finish();
		return result;
	}

	/**
		Following is shallow. A mapped anonymous structure, for instance,
		already is its own head and need not have a compiler-issued handle.
	**/
	function follow(t:Type, once:Bool, abstracts:Bool):Type {
		return switch t {
			case TType(ref, args):
				final decl = ref.get();
				final applied = haxe.macro.TypeTools.applyTypeParameters(decl.type, decl.params, args);
				once ? applied : follow(applied, false, abstracts);
			case TAbstract(ref, [inner]) if (ref.get().module == "StdTypes" && ref.get().name == "Null"):
				once ? t : follow(inner, false, abstracts);
			case TLazy(_) | TMono(_) | TAbstract(_, _):
				abstracts ? wire.followWithAbstracts(t, once) : wire.follow(t, once);
			case TInst(_, _) | TEnum(_, _) | TFun(_, _) | TAnonymous(_) | TDynamic(_): t;
		}
	}

	static function normalizeDefine(name:String):String
		return StringTools.replace(name, "-", "_");

	function hasDefine(name:String):Bool
		return defines.exists(name) || normalizedDefines.exists(normalizeDefine(name));

	function getDefine(name:String):Null<String> {
		final exact = defines.get(name);
		return exact != null ? exact : normalizedDefines.get(normalizeDefine(name));
	}

	/** Only read operations on the post-generation snapshot may be memoized. */
	function call(request:String):String {
		final known = replies.get(request);
		if (known != null)
			return known;
		final message = Wire.openRequest(request);
		final reader = message.reader;
		final result = switch message.name {
			case Wire.DEFINED: Wire.respondBool(hasDefine(reader.string()));
			case Wire.DEFINED_VALUE: Wire.respondOptionalString(getDefine(reader.string()));
			case Wire.REF_GET | Wire.GET_TYPE | Wire.FOLLOW | Wire.FOLLOW_WITH_ABSTRACTS | Wire.TYPE_TO_STRING | Wire.TO_COMPLEX_TYPE | Wire.CURRENT_POS | Wire.TYPE_EXPR | Wire.TYPEOF | Wire.RESOLVE_TYPE | RESOLVE | MODULE:
				final start = Sys.time();
				send(request);
				final response = receive();
				ipc += Sys.time() - start;
				if (message.name != Wire.REF_GET && message.name != Wire.TYPE_EXPR)
					replies.set(request, response);
				return response;
			case other: throw 'Unsupported standalone operation $other';
		}
		reader.finish();
		return result;
	}

	function run():Void {
		final output = getDefine("ocaml_output");
		if (output == null || output.length == 0 || !hasDefine("ocaml_no_build"))
			throw "WireHost requires ocaml_output and ocaml_no_build";
		ContextHost.withRequest(call, {
			getMainExpr: getMainExpr,
			getDefines: () -> defines.copy(),
			getResources: () -> resources.copy(),
			getClassPath: () -> paths.copy(),
			resolvePath: resolve,
			getModule: getModule,
			follow: (t, once) -> follow(t, once, false),
			followWithAbstracts: (t, once) -> follow(t, once, true),
			typeToString: wire.toString,
			toComplexType: wire.toComplexType
		}, () -> {
			final start = Sys.time();
			HostLower.emit(output, program);
			final elapsed = Sys.time() - start;
			Sys.stderr().writeString('WIRE_LOWER seconds=$elapsed ipc=$ipc\n');
		});
	}
}
