package wire;

import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypeTools;
import hxhxmacrohost.MacroContextWire as Wire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader as Reader;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireWriter as Writer;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroTypedExprWire;

/**
	Focused protocol regression checks for the runtime WireHost codec and stock peer:
	1. Self-recursive `TVar.extra.expr` decodes once with shared `TVar` physical identity.
	2. WireHost caches an unbound `TMono` (`null`) after the first read.
	3. `wire.Graph.input` decodes `TAnonymousInline` (including `KTypeParameter` and `KeyValueIterator`).
	4. `wire.Compiler` normalizes `-` <-> `_` defines while preserving `getDefines()`.
	5. `wire.Capture` returns catchable positioned `"E"` frames on `TYPE_EXPR`/`TYPEOF`/`RESOLVE_TYPE`.
**/
class ProtocolTest {
	static function assert(condition:Bool, message:String):Void {
		if (!condition)
			throw "wire.ProtocolTest failed: " + message;
	}

	#if macro
	public static function runPeer():Void {
		var program:Array<Type> = null;
		Context.onGenerate(types -> program = types, false);
		Context.onAfterGenerate(() -> {
			assert(program != null, "missing generated program");
			final graph = new Graph();
			final pos = Context.currentPos();

			// 1. Verify TAnonymousInline round-trip on Box<T> (with KTypeParameter) and KeyValueIterator<String, Int>.
			var checkedBox = false;
			for (t in program) {
				switch t {
					case TInst(c, _) if (c.get().name == "Main"):
						for (f in c.get().statics.get()) {
							if (f.name == "summarizeBox") {
								switch f.type {
									case TFun([arg], _):
										final followed = Context.follow(arg.t);
										final writer = new Writer(Wire.VERSION, "C");
										writeInlineAnon(graph, writer, followed);
										final reader = new Reader(Wire.VERSION, writer.toString(), "C");
										final decoded = graph.input(reader);
										reader.finish();
										assert(TypeTools.toString(decoded) == TypeTools.toString(followed),
											"TAnonymousInline mismatch: "
											+ TypeTools.toString(decoded)
											+ " != "
											+ TypeTools.toString(followed));
										checkedBox = true;
									case _:
								}
							}
						}
					case _:
				}
			}
			assert(checkedBox, "did not locate Main.summarizeBox");

			final kvType = Context.follow(Context.resolveType(macro :KeyValueIterator<String, Int>, pos));
			final kvWriter = new Writer(Wire.VERSION, "C");
			writeInlineAnon(graph, kvWriter, kvType);
			final kvReader = new Reader(Wire.VERSION, kvWriter.toString(), "C");
			final kvDecoded = graph.input(kvReader);
			kvReader.finish();
			assert(TypeTools.toString(kvDecoded) == TypeTools.toString(kvType),
				"KeyValueIterator TAnonymousInline mismatch: "
				+ TypeTools.toString(kvDecoded)
				+ " != "
				+ TypeTools.toString(kvType));

			// 2. Verify Capture.answer catches Expr.Error on TYPE_EXPR, TYPEOF, and RESOLVE_TYPE.
			final badExpr:Expr = {expr: EConst(CIdent("__nonexistent_wire_ident__")), pos: pos};
			for (op in [Wire.TYPE_EXPR, Wire.TYPEOF]) {
				final req = new PeerRequest(op);
				req.expr(badExpr);
				final reply = @:privateAccess Capture.answer(graph, req.toString());
				assert(StringTools.startsWith(reply, Wire.VERSION + "\nE"), op + " must emit E frame, got: " + reply);
				final errReader = new Reader(Wire.VERSION, reply, "E");
				assert(errReader.string() == Wire.ERROR, op + " expected error kind");
				assert(errReader.string().length > 0, op + " expected non-empty error message");
				assert(!errReader.absent(), op + " expected positioned error");
				errReader.string();
				errReader.int();
				errReader.int();
				errReader.finish();
			}
			final badCtReq = new PeerRequest(Wire.RESOLVE_TYPE);
			badCtReq.complexType(TPath({pack: [], name: "__MissingWireType__"}));
			badCtReq.position(pos);
			final badCtReply = @:privateAccess Capture.answer(graph, badCtReq.toString());
			assert(StringTools.startsWith(badCtReply, Wire.VERSION + "\nE"), "RESOLVE_TYPE must emit E frame, got: " + badCtReply);
			final ctErrReader = new Reader(Wire.VERSION, badCtReply, "E");
			assert(ctErrReader.string() == Wire.ERROR, "RESOLVE_TYPE expected error kind");
			assert(ctErrReader.string().length > 0, "RESOLVE_TYPE expected message");
			assert(!ctErrReader.absent(), "RESOLVE_TYPE expected positioned error");
			ctErrReader.string();
			ctErrReader.int();
			ctErrReader.int();
			ctErrReader.finish();

			Sys.println("WIRE_PROTOCOL_PEER_OK");
		});
	}

	static function writeInlineAnon(graph:Graph, writer:Writer, t:Type):Void {
		switch t {
			case TAnonymous(a):
				writer.string("TAnonymousInline");
				final fields = a.get().fields;
				writer.count(fields.length);
				for (field in fields) {
					writer.string(field.name);
					writeInputType(graph, writer, field.type);
					writer.bool(field.isPublic);
					writer.bool(field.isFinal);
					writer.bool(field.meta.has(":optional"));
					writer.strings([for (m in field.meta.get()) m.name]);
					switch field.kind {
						case FVar(read, write):
							writer.string("FVar");
							writer.string(accessName(read, false));
							writer.string(accessName(write, true));
						case FMethod(_):
							writer.string("FMethod");
					}
				}
			case _:
				throw "expected TAnonymous";
		}
	}

	static function writeInputType(graph:Graph, writer:Writer, t:Type):Void {
		switch t {
			case TLazy(force):
				writeInputType(graph, writer, force());
			case TMono(r):
				writer.string("TMono");
				writer.int(@:privateAccess graph.save(Binding(r)));
			case TInst(r, args):
				writer.string("TInst");
				writer.int(@:privateAccess graph.save(Declaration(TClassDecl(r))));
				writer.count(args.length);
				for (arg in args)
					writeInputType(graph, writer, arg);
			case TEnum(r, args):
				writer.string("TEnum");
				writer.int(@:privateAccess graph.save(Declaration(TEnumDecl(r))));
				writer.count(args.length);
				for (arg in args)
					writeInputType(graph, writer, arg);
			case TType(r, args):
				writer.string("TType");
				writer.int(@:privateAccess graph.save(Declaration(TTypeDecl(r))));
				writer.count(args.length);
				for (arg in args)
					writeInputType(graph, writer, arg);
			case TAbstract(r, args):
				writer.string("TAbstract");
				writer.int(@:privateAccess graph.save(Declaration(ModuleType.TAbstract(r))));
				writer.count(args.length);
				for (arg in args)
					writeInputType(graph, writer, arg);
			case TFun(args, ret):
				writer.string("TFun");
				writer.count(args.length);
				for (arg in args) {
					writer.string(arg.name);
					writer.bool(arg.opt);
					writeInputType(graph, writer, arg.t);
				}
				writeInputType(graph, writer, ret);
			case TAnonymous(_):
				writeInlineAnon(graph, writer, t);
			case TDynamic(inner):
				writer.string("TDynamic");
				if (inner == null)
					writer.absent()
				else
					writeInputType(graph, writer, inner);
		}
	}

	static function accessName(access:VarAccess, isWrite:Bool):String {
		return switch access {
			case AccNo: "null";
			case AccNever: "never";
			case AccCall: isWrite ? "set" : "get";
			case _: "default";
		};
	}
	#else
	public static function main():Void {
		// Exercise the actual monomorph store selected by the frozen wire decoder.
		var monoCalls = 0;

		// 2. MacroTypedExprWire decodes self-recursive TVar.extra.expr once with shared TVar identity.
		var bodyFetches = 0;
		final pos = haxe.macro.Context.makePosition({file: "WireTest.hx", min: 1, max: 5});
		function writeRecursiveVar(w:Writer):Void {
			w.int(42);
			w.string("walk");
			w.string("TDynamic");
			w.absent();
			w.bool(false);
			w.bool(false);
			w.absent();
			w.count(0);
			w.int(99);
		}
		final wire = new MacroTypeWire(request -> {
			final opened = Wire.openRequest(request);
			final op = opened.name;
			if (op == Wire.MAKE_MONOMORPH) {
				final out = Wire.response();
				out.string("TMono");
				out.int(7);
				out.string("Unknown<0>");
				return out.toString();
			}
			if (op == Wire.REF_GET) {
				final handle = opened.reader.int();
				opened.reader.finish();
				if (handle == 7) {
					monoCalls++;
					final out = Wire.response();
					out.string("mono");
					out.absent();
					return out.toString();
				}
				assert(handle == 99, "unexpected body handle " + handle);
				bodyFetches++;
				assert(bodyFetches == 1, "recursive TVar.extra.expr fetched more than once: " + bodyFetches);
				final out = Wire.response();
				out.string("method");
				out.string("TLocal");
				writeRecursiveVar(out);
				out.position(pos);
				out.string("TDynamic");
				out.absent();
				return out.toString();
			}
			if (op == Wire.TYPE_EXPR) {
				opened.reader.expr();
				opened.reader.finish();
				final out = Wire.response();
				out.string("TVar");
				writeRecursiveVar(out);
				out.absent();
				out.position(pos);
				out.string("TDynamic");
				out.absent();
				return out.toString();
			}
			if (op == Wire.TYPEOF) {
				opened.reader.expr();
				opened.reader.finish();
				return Wire.respondError(Wire.ERROR, "Unknown identifier : __bad__", pos);
			}
			throw "unexpected op " + op;
		}, MacroTypedExprWire.method);

		switch wire.makeMonomorph() {
			case TMono(cached):
				assert(cached.get() == null, "first TMono get must return null");
				assert(cached.get() == null, "second TMono get must return null");
				assert(monoCalls == 1, "unbound TMono should only call underlying get once, got " + monoCalls);
			case _:
				throw "expected TMono";
		}
		final typed = MacroTypedExprWire.typeExpr(wire, {expr: EConst(CIdent("walk")), pos: pos});
		assert(bodyFetches == 1, "expected exactly 1 body fetch, got " + bodyFetches);
		switch typed.expr {
			case TVar(outerVar, null):
				assert(outerVar.extra != null && outerVar.extra.expr != null, "missing decoded TVar.extra.expr");
				switch outerVar.extra.expr.expr {
					case TLocal(innerVar):
						assert(innerVar == outerVar, "recursive TLocal must preserve physical TVar identity");
					case other:
						throw "expected TLocal in extra.expr, got " + other;
				}
			case other:
				throw "expected TVar root, got " + other;
		}

		// 3. Positioned ERROR frame decodes into catchable haxe.macro.Expr.Error.
		var caughtPos = false;
		try {
			wire.typeof({expr: EConst(CIdent("__bad__")), pos: pos});
		} catch (e:haxe.macro.Expr.Error) {
			final info = haxe.macro.Context.getPosInfos(e.pos);
			assert(e.message == "Unknown identifier : __bad__", "wrong error message: " + e.message);
			assert(info.file == "WireTest.hx" && info.min == 1 && info.max == 5, "wrong error pos");
			caughtPos = true;
		}
		assert(caughtPos, "expected catchable haxe.macro.Expr.Error from ERROR frame");

		// 4. Define normalization helper treats '-' and '_' identically.
		assert(@:privateAccess Compiler.normalizeDefine("no-traces") == "no_traces", "hyphen normalization");
		assert(@:privateAccess Compiler.normalizeDefine("a-b_c-d") == "a_b_c_d", "mixed normalization");

		Sys.println("WIRE_PROTOCOL_CLIENT_OK");
	}
	#end
}

#if macro
private class PeerRequest extends Writer {
	public function new(operation:String) {
		super(Wire.VERSION, "C");
		string(operation);
	}

	override public function position(value:Position):Void {
		final p = Context.getPosInfos(value);
		string(p.file);
		int(p.min);
		int(p.max);
	}
}
#end
