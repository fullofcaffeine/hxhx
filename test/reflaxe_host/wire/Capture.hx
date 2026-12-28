package wire;

import haxe.macro.Context;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import hxhxmacrohost.MacroContextWire as Wire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import wire.Protocol;

/** Stock-Haxe peer. Keep the compiler and its opaque references alive for exactly one generation. */
function register():Void {
	reflaxe.ocaml.OcamlTargetDefinition.prepareHost();
	var program:Array<Type> = null;
	Context.onGenerate(types -> program = types, false);
	Context.onAfterGenerate(() -> {
		if (program == null)
			throw "Missing typed program";
		final graph = new Graph();
		final initial = new Answer();
		initial.strings(Context.getClassPath());
		final defines = Context.getDefines();
		final names = [for (key in defines.keys()) key];
		initial.count(names.length);
		for (key in names) {
			initial.string(key);
			initial.string(defines.get(key));
		}
		final resources = Context.getResources();
		final files = [for (key in resources.keys()) key];
		initial.count(files.length);
		for (key in files) {
			initial.string(key);
			initial.string(resources.get(key).toHex());
		}
		#if (reflaxe.only_generate || reflaxe.generate_everything_except)
		// These switches are compiled only into the pinned framework's macro VM.
		// Ask that implementation which roots to send, preserving the original types.
		program = program.filter(t -> {
			final decl = @:privateAccess reflaxe.lifecycle.CompleteProgramTypeCapture.toModuleType(t);
			return @:privateAccess reflaxe.ReflectCompiler.applyModuleFilters([decl]).length != 0;
		});
		#end
		graph.types(initial, program);
		graph.body(initial, Context.getMainExpr());
		if (receive() != BEGIN)
			throw "Invalid WireHost handshake";
		send(initial.toString());
		while (true) {
			final request = receive();
			if (request == DONE)
				break;
			send(answer(graph, request));
		}
	});
}

/** Keep stock type operations authoritative, including on types synthesized by Reflaxe. */
private function answer(graph:Graph, request:String):String {
	final reader = new Query(Wire.VERSION, request, "C");
	final operation = reader.string();
	final out = new Answer();
	switch operation {
		case Wire.TYPE_EXPR:
			final expr = reader.expr();
			reader.finish();
			try {
				graph.typed(out, Context.typeExpr(expr));
			} catch (e:haxe.macro.Expr.Error) {
				return fail(Wire.ERROR, e.message, e.pos);
			} catch (e:String) {
				return fail(Wire.ERROR, e);
			}
			return out.toString();
		case Wire.TYPEOF:
			final expr = reader.expr();
			reader.finish();
			try {
				graph.type(out, Context.typeof(expr));
			} catch (e:haxe.macro.Expr.Error) {
				return fail(Wire.ERROR, e.message, e.pos);
			} catch (e:String) {
				return fail(Wire.ERROR, e);
			}
			return out.toString();
		case Wire.RESOLVE_TYPE:
			final syntax = reader.complexType();
			final pos = reader.position();
			reader.finish();
			try {
				graph.type(out, Context.resolveType(syntax, pos));
			} catch (e:haxe.macro.Expr.Error) {
				return fail(Wire.ERROR, e.message, e.pos);
			} catch (e:String) {
				return fail(Wire.ERROR, e);
			}
			return out.toString();
		case Wire.REF_GET:
			graph.record(out, reader.int());
		case Wire.GET_TYPE:
			final name = reader.string();
			final t = try Context.getType(name) catch (e:String) return Wire.respondError(Wire.ERROR, e);
			graph.type(out, t);
		case Wire.TYPE_TO_STRING:
			out.string(TypeTools.toString(graph.input(reader)));
		case Wire.TO_COMPLEX_TYPE:
			out.optionalComplexType(Context.toComplexType(graph.input(reader)));
		case Wire.FOLLOW | Wire.FOLLOW_WITH_ABSTRACTS:
			final t = graph.input(reader);
			final once = reader.bool();
			graph.type(out, operation == Wire.FOLLOW ? Context.follow(t, once) : Context.followWithAbstracts(t, once));
		case Wire.CURRENT_POS:
			out.position(Context.currentPos());
		case MODULE:
			final name = reader.string();
			final types = try Context.getModule(name) catch (e:String) return Wire.respondError(Wire.ERROR, e);
			graph.types(out, types);
		case RESOLVE:
			final name = reader.string();
			try
				out.string(Context.resolvePath(name))
			catch (e:String)
				return Wire.respondError(Wire.ERROR, e);
		case other:
			throw 'Unsupported WireHost request $other';
	}
	reader.finish();
	return out.toString();
}

/** Reconstruct opaque positions before passing any received syntax to stock Haxe. */
private class Query extends MacroSyntaxWireReader {
	override public function position():haxe.macro.Expr.Position {
		final file = string();
		final min = int();
		final max = int();
		return Context.makePosition({file: file, min: min, max: max});
	}
}

private function fail(kind:String, message:String, ?pos:haxe.macro.Expr.Position):String {
	final out = new Answer("E");
	out.string(kind);
	out.string(message == null ? "" : message);
	out.optionalPosition(pos);
	return out.toString();
}

/** Eval positions are opaque. Use the compiler API even for positions nested in metadata. */
private class Answer extends MacroSyntaxWireWriter {
	public function new(kind:String = "R")
		super(Wire.VERSION, kind);

	override public function position(value:haxe.macro.Expr.Position):Void {
		final p = Context.getPosInfos(value);
		string(p.file);
		int(p.min);
		int(p.max);
	}
}
